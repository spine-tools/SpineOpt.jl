#############################################################################
# Copyright (C) 2017 - 2021 Spine project consortium
# Copyright SpineOpt contributors
#
# This file is part of SpineOpt.
#
# SpineOpt is free software: you can redistribute it and/or modify
# it under the terms of the GNU Lesser General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# SpineOpt is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
# GNU Lesser General Public License for more details.
#
# You should have received a copy of the GNU Lesser General Public License
# along with this program.  If not, see <http://www.gnu.org/licenses/>.
#############################################################################
import MetaGraphsNext

"""
    preprocess_data_structure()

Preprocess input data structure for SpineOpt.

Runs a number of other functions processing different aspecs of the input data in sequence.
"""
function preprocess_data_structure()
    check_model_object()
    generate_is_candidate()
    update_connection_investment_power_flow_impact_active()
    expand_model_default_relationships()
    expand_node__stochastic_structure()
    expand_units_on__stochastic_structure()
    generate_report()
    generate_report__output()
    generate_model__report()
    add_required_outputs()
    process_lossless_bidirectional_connections()
    # NOTE: generate direction before doing anything that calls `connection__from_node` or `connection__to_node`,
    # so we don't corrupt the lookup cache
    # Remember to add the created entities into preprocessing_template!
    generate_direction_and_reorganise_classes()
    generate_node_has_physics(:has_voltage_angle, :voltage_angle_physics)
    generate_node_has_physics(:has_pressure, :pressure_physics)
    generate_node_has_physics(:has_acflow, :acflow_physics)
    generate_ptdf_lodf()
    generate_benders_iteration()
    generate_is_boundary()
    generate_connection_admittance()
    generate_default_ac_flow_tangency_points()
    generate_unit_commitment_parameters()
    generate_is_representative() # Generate this before `starting_point`s
    generate_starting_point()
end

"""
    generate_is_candidate()

Generate `is_candidate` parameter for the `node`, `unit` and `connection` `ObjectClass`es.
Note: `is_candidate` is `false` when `candidate_units/connections/storages` is set to 0, not defined,
or `investment_variable_type` is set to `none`.
"""
function generate_is_candidate()
    add_object_parameter_values!(
        connection,
        Dict(
            c => Dict(:is_candidate => parameter_value(true)) for
            c in _nz_indices(investment_count_max_cumulative, connection) if
            investment_variable_type(connection=c) != :none
        ),
    )
    add_object_parameter_values!(
        unit,
        Dict(
            u => Dict(:is_candidate => parameter_value(true)) for
            u in _nz_indices(investment_count_max_cumulative, unit) if
            investment_variable_type(unit=u) != :none
        ),
    )
    add_object_parameter_values!(
        node,
        Dict(
            n => Dict(:is_candidate => parameter_value(true)) for
            n in _nz_indices(storage_investment_count_max_cumulative, node) if
            storage_investment_variable_type(node=n) != :none
        ),
    )
end

# Keeping an option without class in case it is needed later
_nz_indices(p::Parameter) = (first(x) for x in indices_as_tuples(p) if !iszero(p(; x...)))
_nz_indices(p::Parameter, class::Union{ObjectClass,RelationshipClass}) =
    (first(x) for x in indices_as_tuples(p, class) if !iszero(p(; x...)))

function update_connection_investment_power_flow_impact_active()
    if isempty(connection(is_candidate=true))
        instance = first(model())
        add_object_parameter_values!(
            model,
            Dict(instance => Dict(:connection_investment_power_flow_impact_active => parameter_value(false))),
        )
    end
end

"""
    expand_node__stochastic_structure()

Expand the `node__stochastic_structure` `RelationshipClass` for with individual `nodes` in `node_groups`.
"""
function expand_node__stochastic_structure()
    add_relationships!(
        node__stochastic_structure,
        [(n, stochastic_structure) for (ng, stochastic_structure) in node__stochastic_structure() for n in members(ng)],
    )
end

"""
    expand_units_on__stochastic_structure()

Expand the `units_on__stochastic_structure` `RelationshipClass` for with individual `units` in `unit_groups`.
"""
function expand_units_on__stochastic_structure()
    add_relationships!(
        units_on__stochastic_structure,
        [
            (u, stochastic_structure) for (ug, stochastic_structure) in units_on__stochastic_structure() for
            u in members(ug)
        ],
    )
end

"""
    process_lossless_bidirectional_connections()

Add connection relationships for connection_type=:connection_type_lossless_bidirectional.

For connections with this parameter set, only a connection__from_node and connection__to_node need be set
and this function creates the additional relationships on the fly.
"""
function process_lossless_bidirectional_connections()
    function _connection_pvals(conn, conn_cap_pvals, conn_emergency_cap_values)
        pvals = Dict{Symbol,ParameterValue}(:capacity_to_flow_conversion_factor => parameter_value(1.0))
        conn_cap = get(conn_cap_pvals, conn, nothing)
        conn_emergency_cap = get(conn_emergency_cap_values, conn, nothing)
        conn_cap !== nothing && (pvals[:capacity_per_connection] = parameter_value(conn_cap))
        conn_emergency_cap !== nothing && (pvals[:connection_emergency_capacity] = parameter_value(conn_emergency_cap))
        pvals
    end
    conn_from = (
        (conn, first(connection__from_node(connection=conn))) for
        conn in connection(connection_type=:connection_type_lossless_bidirectional)
    )
    conn_from_to = [
        (conn, from, first(x for x in connection__to_node(connection=conn) if x != from)) for (conn, from) in conn_from
    ]
    isempty(conn_from_to) && return
    # New rels
    new_connection__from_node_rels = [(conn, n) for (conn, x, y) in conn_from_to for n in (x, y)]
    new_connection__to_node_rels = [(conn, n) for (conn, x, y) in conn_from_to for n in (x, y)]
    new_connection__node__node_rels =
        collect((conn, n1, n2) for (conn, x, y) in conn_from_to for (n1, n2) in ((x, y), (y, x)))
    # New pvals
    conn_caps = (
        (conn, capacity_per_connection(connection=conn, node=n, _strict=false, _raw=true)) for
        (conn, n) in Iterators.flatten((new_connection__from_node_rels, new_connection__to_node_rels))
    )
    conn_emergency_caps = (
        (conn, connection_emergency_capacity(connection=conn, node=n, _strict=false, _raw=true)) for
        (conn, n) in Iterators.flatten((new_connection__from_node_rels, new_connection__to_node_rels))
    )
    conn_cap_pvals = Dict(conn => val for (conn, val) in conn_caps if val !== nothing)
    conn_emergency_cap_values = Dict(conn => val for (conn, val) in conn_emergency_caps if val !== nothing)
    new_connection__from_node_parameter_values = Dict(
        (conn, n) => _connection_pvals(conn, conn_cap_pvals, conn_emergency_cap_values) for
        (conn, n) in new_connection__from_node_rels
    )
    new_connection__to_node_parameter_values = Dict(
        (conn, n) => _connection_pvals(conn, conn_cap_pvals, conn_emergency_cap_values) for
        (conn, n) in new_connection__to_node_rels
    )
    new_connection__node__node_parameter_values = Dict(
        (conn, n1, n2) => Dict(:fix_ratio_out_in_connection_flow => parameter_value(1.0)) for
        (conn, n1, n2) in new_connection__node__node_rels
    )
    add_relationship_parameter_values!(connection__from_node, new_connection__from_node_parameter_values)
    add_relationship_parameter_values!(connection__to_node, new_connection__to_node_parameter_values)
    add_relationship_parameter_values!(connection__node__node, new_connection__node__node_parameter_values)
end

"""
    generate_direction_and_reorganise_classes()

Generate `direction` `Object`s and reorganise affected relationships.
"""
function generate_direction_and_reorganise_classes()
    from_node = direction(:from_node)
    to_node = direction(:to_node)
    # Add `direction` to the mapped classes.
    directions_by_class = [
        node__to_unit => from_node,
        unit__to_node => to_node,
        connection__from_node => from_node,
        connection__to_node => to_node,
        connection__from_node__user_constraint => from_node,
        connection__to_node__user_constraint => to_node,
        unit_flow__investment_group => Dict(
            [:unit, :node, :investment_group] => to_node,
            [:node, :unit, :investment_group] => from_node
        ),
        unit_flow__unit_flow => Dict(
            [:node, :unit, :node, :unit] => [from_node, from_node],
            [:node, :unit, :unit, :node] => [from_node, to_node],
            [:unit, :node, :node, :unit] => [to_node, from_node],
            [:unit, :node, :unit, :node] => [to_node, to_node]
        ),
        unit_flow__user_constraint => Dict(
            [:unit, :node, :user_constraint] => to_node,
            [:node, :unit, :user_constraint] => from_node
        ),
    ]
    for (cls, d) in directions_by_class
        _add_dimension!(cls, d)
    end
    # Reorganise the dimensions of some affected classes
    cnd_uc = [:connection, :node, :direction, :user_constraint]
    dimensions_by_class = [
        node__to_unit => [:unit, :node, :direction],
        unit_flow__investment_group => [:unit, :node, :direction, :investment_group],
        unit_flow__unit_flow => [:unit1, :node1, :direction1, :unit2, :node2, :direction2],
        unit_flow__user_constraint => [:unit, :node, :direction, :user_constraint],
        connection__to_node__user_constraint => cnd_uc,
        connection__from_node__user_constraint => cnd_uc,
    ]
    for (cls, dims) in dimensions_by_class
        _reorder_dimensions!(cls, dims)
    end
end

#=
NOTE!
The following `_add_dimension!` and `_reorder_dimensions!` exist solely for preprocessing
new SpineInterface v1 data structures, and use `MetaGraphsNext.jl` under the hood.
Thus, the syntax might not make sense in a purely SpineOpt.jl context.
These functions are necessary for SpineOpt.jl preprocessing and
allow for breaking the consistency of the underlying data structure.
They were not included in SpineInterface.jl as a result.
=#
"""
    _add_dimension!(rc::RelationshipClass, name, obj)

Add `obj` as a new dimension at the end of `rc` relationships and parameter values.

`name` and `obj` can also be `Vector`s for adding multiple objects and dimensions at once.
`name` can be omitted if desired, in which case it will be deduced from `obj.class_name`.
"""
function _add_dimension!(rc::RelationshipClass, name::Symbol, obj::Object)
    _add_dimension!(rc, [name], [obj])
end
function _add_dimension!(rc::RelationshipClass, obj::Object)
    _add_dimension!(rc, [obj.class_name], [obj])
end
function _add_dimension!(rc::RelationshipClass, objs::Vector{Object})
    _add_dimension!(rc, getproperty.(objs, :class_name), objs)
end
function _add_dimension!(rc::RelationshipClass, names::Vector{Symbol}, objs::Vector{Object})
    if length(names) != length(objs)
        throw(ArgumentError("Length of `names` and `objs` must match!"))
    end
    if length(rc.dimension_combinations) > 1
        throw(ArgumentError("$rc has ambiguous dimensions, Dict required for mapping!"))
    else
        _add_dimension!(rc, names, Dict(only(rc.intact_dimension_combinations) => objs))
    end
end
function _add_dimension!(rc::RelationshipClass, dim_perm_map::Dict{Vector{Symbol}, Object})
    _add_dimension!(rc, Dict(vs => [obj] for (vs, obj) in dim_perm_map))
end
function _add_dimension!(rc::RelationshipClass, dim_perm_map::Dict{Vector{Symbol}, Vector{Object}})
    _add_dimension!(
        rc,
        only(unique(getproperty.(vo, :class_name) for vo in values(dim_perm_map))),
        dim_perm_map
    )
end
function _add_dimension!(
    rc::RelationshipClass,
    names::Vector{Symbol},
    dim_perm_map::Dict{Vector{Symbol}, Vector{Object}}
)
    SI = SpineInterface
    initial_d = SI.atomic_dimensionality(rc.entity_class_graph, rc.name) # Existing dimension count
    atom_cache = Vector{SI.Atom}(undef, SI.atomic_dimensionality(rc.vertex))
    for ent in rc.vertex.entities # Add dimensions to entities
        SI.fill_atoms!(atom_cache, rc.vertex.relationship_graph, ent)
        ent_intact_dims = first.(atom_cache) # Current entity dimensions.
        objs = get(dim_perm_map, ent_intact_dims, nothing)
        isnothing(objs) && throw(ArgumentError("Missing dimension permutation! $ent_intact_dims"))
        atoms = Tuple(n => o for (n, o) in zip(names, getproperty.(objs, :name)))
        for (i, atom_label) in enumerate(atoms)
            rc.vertex.relationship_graph[atom_label] = nothing
            if !SI.MetaGraphsNext.haskey(rc.vertex.relationship_graph, atom_label, ent)
                rc.vertex.relationship_graph[atom_label, ent] = [initial_d + i]
            else
                push!(rc.vertex.relationship_graph[atom_label, ent], initial_d + i)
            end
        end
    end
    for (i, dimension) in enumerate(names)
        if initial_d > 0 # Need to increment atomic dimensionality when manipulating an existing class
            push!(rc.entity_class_graph[rc.name].atomic_dimension_choices, [dimension])
            rc.entity_class_graph[rc.name].relationship_graph[].atomic_dimensionality += 1
        end
        if !SI.MetaGraphsNext.haskey(rc.entity_class_graph, dimension, rc.name)
            rc.entity_class_graph[dimension, rc.name] = [initial_d + i]
        else
            push!(rc.entity_class_graph[dimension, rc.name], initial_d + i)
        end
    end
    for (intact_dims, dims) in zip(rc.intact_dimension_combinations, rc.dimension_combinations)
        append!(intact_dims, names) # Add new dimension names to the intact dims.
        SI._uniquefy!(append!(dims, names), intact_dims) # Update unique dimension names
    end
    nothing # No need to tweak parameter values, as these are mapped to the entity "index"?
end

"""
    _reorder_dimensions!(rc::RelationshipClass, dims::Vector)

Reordering the dimensions of `rc` in-place according to `dims`.

Note that `dims` needs to correspond to the `dimension_combinations`
field, not the `intact_dimension_combinations` field!

Returns the `rc` [`RelationshipClass`](@ref) with the reordered dimensions.
"""
function _reorder_dimensions!(rc::RelationshipClass, dims::Vector{Symbol})
    perm_map = Dict(
        intacts => SpineInterface._find_permutation(combs, dims)
        for (intacts, combs) in zip(
            rc.intact_dimension_combinations, rc.dimension_combinations
        )
    )
    return _reorder_dimensions!(rc, perm_map)
end
function _reorder_dimensions!(rc::RelationshipClass, perm_map::Dict{Vector{Symbol}, <:Vector{<:Integer}})
    atoms = Vector{SpineInterface.Atom}(undef, SpineInterface.atomic_dimensionality(rc.vertex))
    vertex = rc.vertex
    for ent in vertex.entities
        SpineInterface.fill_atoms!(atoms, vertex.relationship_graph, ent)
        ent_intact_dims = first.(atoms)
        permutation = get(perm_map, ent_intact_dims, nothing)
        isnothing(permutation) && throw(ArgumentError("Missing dimension permutation! $ent_intact_dims"))
        for atom in MetaGraphsNext.inneighbor_labels(vertex.relationship_graph, ent)
            dimension_is = vertex.relationship_graph[atom, ent]
            for (i, dimension_i) in enumerate(dimension_is)
                dimension_is[i] = permutation[dimension_i]
            end
        end
    end
    for (intacts, dims) in zip( # Permute dimension name lists
        rc.intact_dimension_combinations,
        rc.dimension_combinations,
    )
        perm = invperm(perm_map[intacts])
        permute!(dims, perm)
        permute!(intacts, perm)
    end
    # Ensure uniqueness of dimension combinations.
    unique!(rc.intact_dimension_combinations)
    unique!(rc.dimension_combinations)
    # Revise `atomic_dimension_choices`
    atoms = rc.vertex.atomic_dimension_choices
    empty!(atoms)
    for intacts in rc.intact_dimension_combinations
        for (i, intact) in enumerate(intacts)
            if length(atoms) < i
                push!(atoms, [intact])
            else
                if !in(intact, atoms[i])
                    push!(atoms[i], intact)
                end
            end
        end
    end
    return rc::RelationshipClass
end

"""
    generate_node_has_physics()

Generate a boolean parameter to the `node` `ObjectClass` based on whether connected grids include a specific physics
type.
"""
function generate_node_has_physics(parameter_name::Symbol, physics_key::Symbol)
    function _new_node_physics(n)
        matching_grids = Tuple(g for g in node__grid(node=n) if physics_type(grid=g) == physics_key)
        Dict(parameter_name => parameter_value(!isempty(matching_grids)))
    end
    add_object_parameter_values!(node, Dict(n => _new_node_physics(n) for n in node()))
end

"""
    generate_node_has_ptdf()

Generate `has_ptdf` and `ptdf_duration` parameters associated to the `node` `ObjectClass`.
"""
function generate_node_has_ptdf()
    function _new_node_pvals(n)
        ptdf_comms = Tuple(g for g in node__grid(node=n) if physics_type(grid=g) in (:lodf_physics, :ptdf_physics))
        ptdf_durations = [physics_duration(grid=g, _strict=false) for g in ptdf_comms]
        filter!(!isnothing, ptdf_durations)
        ptdf_duration = isempty(ptdf_durations) ? nothing : minimum(ptdf_durations)
        Dict(:has_ptdf => parameter_value(!isempty(ptdf_comms)), :ptdf_duration => parameter_value(ptdf_duration))
    end
    add_object_parameter_values!(node, Dict(n => _new_node_pvals(n) for n in node()))
end

"""
    generate_connection_has_ptdf()

Generate `has_ptdf` and `ptdf_duration` parameter associated to the `connection` `ObjectClass`.
"""
function generate_connection_has_ptdf()
    function _new_connection_pvals(conn)
        from_nodes = connection__from_node(connection=conn, direction=anything)
        to_nodes = connection__to_node(connection=conn, direction=anything)
        is_bidirectional = length(from_nodes) == 2 && isempty(symdiff(from_nodes, to_nodes))
        is_loseless =
            length(from_nodes) == 2 &&
            fix_ratio_out_in_connection_flow(; connection=conn, zip((:node1, :node2), from_nodes)..., _strict=false) ==
            1
        has_ptdf_ = is_bidirectional && is_loseless && all(has_ptdf(node=n) for n in from_nodes)
        ptdf_durations = [ptdf_duration(node=n, _default=nothing, _strict=false) for n in from_nodes]
        filter!(!isnothing, ptdf_durations)
        ptdf_duration_ = isempty(ptdf_durations) ? nothing : minimum(ptdf_durations)
        Dict(:has_ptdf => parameter_value(has_ptdf_), :ptdf_duration => parameter_value(ptdf_duration_))
    end
    add_object_parameter_values!(connection, Dict(conn => _new_connection_pvals(conn) for conn in connection()))
    push_class!(has_ptdf, connection)
    push_class!(ptdf_duration, connection)
end

"""
    generate_connection_has_lodf()

Generate `has_lodf` and `connnection_lodf_tolerance` parameters associated to the `connection` `ObjectClass`.
"""
function generate_connection_has_lodf()
    function _new_connection_pvals(conn)
        lodf_comms = Tuple(
            g for g in grid(physics_type=:lodf_physics) if
            issubset(connection__from_node(connection=conn, direction=anything), node__grid(grid=g))
        )
        Dict(
            :has_lodf => parameter_value(!isempty(lodf_comms)),
            :connnection_lodf_tolerance =>
                parameter_value(reduce(max, (lodf_tolerance(grid=g) for g in lodf_comms); init=0.05)),
        )
    end
    add_object_parameter_values!(
        connection, Dict(conn => _new_connection_pvals(conn) for conn in connection(has_ptdf=true))
    )
end

function _build_ptdf(connections, nodes, unavailable_connections=Set())
    node_count = length(nodes)
    conn_count = length(connections)
    node_numbers = Dict(n => ix for (ix, n) in enumerate(nodes))
    A = zeros(Float64, node_count, conn_count)  # incidence_matrix
    inv_X = zeros(Float64, conn_count, conn_count)
    for (ix, conn) in enumerate(connections)
        # NOTE: always assume that the flow goes from the first to the second node in `connection__from_node`
        # CAUTION: this assumption works only for bi-directional connections with 2 nodes as required in the ptdf calculation
        n_from, n_to = connection__from_node(connection=conn, direction=anything)
        A[node_numbers[n_from], ix] = 1
        A[node_numbers[n_to], ix] = -1
        reactance_ = max(reactance(connection=conn, _default=0), 1e-6)
        if conn in unavailable_connections
            reactance_ *= 1e3
        end
        inv_X[ix, ix] = reactance_base(connection=conn) / reactance_
    end
    i = findfirst(n -> node_opf_type(node=n) == :node_opf_type_reference, nodes)
    if i === nothing
        error("slack node not found - please set `node_opf_type` to \"node_opf_type_reference\" for one of your nodes")
    end
    slack = nodes[i]
    slack_position = node_numbers[slack]
    B = gemm(
        'N',
        'T',
        gemm('N', 'N', A[setdiff(1:end, slack_position), 1:end], inv_X),
        A[setdiff(1:end, slack_position), 1:end],
    )
    B, bipiv, binfo = getrf!(B)
    if binfo < 0
        error("illegal argument in inputs")
    elseif binfo > 0
        error_msg = "singular value in factorization"
        islands = _islands(nodes)
        island_count = length(islands)
        if island_count > 1
            islands_str = join((string(k, ": ", join(island, ", ")) for (k, island) in enumerate(islands)), "\n\n")
            error_msg = string(
                error_msg,
                " - please make sure your network is fully connected\n\n",
                "Currently, the network consists of $island_count islands: \n\n$islands_str",
            )
        end
        error(error_msg)
    end
    S_ = gemm('N', 'N', gemm('N', 'T', inv_X, A[setdiff(1:end, slack_position), :]), getri!(B, bipiv))
    hcat(S_[:, 1:(slack_position - 1)], zeros(conn_count), S_[:, slack_position:end])
end

"""
    _islands(nodes)

An Array where each element is itself an Array of node Objects corresponding to an island.
"""
function _islands(nodes)
    visited = Dict(n => false for n in nodes)
    islands = []
    for n in keys(visited)
        if !visited[n]
            island = Object[]
            push!(islands, island)
            _visit!(n, visited, island)
        end
    end
    islands
end

"""
Recursively visit nodes starting at given one `n` and add them to the `island` Array.
"""
function _visit!(n, visited, island)
    visited[n] = true
    push!(island, n)
    connected_nodes = (
        connected_n for conn in connection__from_node(node=n, direction=anything) for
        connected_n in connection__from_node(connection=conn, direction=anything) if
        connected_n != n && connected_n in keys(visited)
    )
    for connected_n in connected_nodes
        if !visited[connected_n]
            _visit!(connected_n, visited, island)
        end
    end
end

"""
    _ptdf_unfiltered_values()

Calculate the raw values of the `ptdf_unfiltered` parameter (will contain very small values).
"""
function _ptdf_unfiltered_values()
    nodes = node(has_ptdf=true)
    isempty(nodes) && return Dict()
    connections = connection(has_ptdf=true)
    unavailable_connections_by_ind = Dict{Any,Set}(:nothing => Set())
    for conn in connections
        for (ind, val) in indexed_values(availability_factor(connection=conn))
            if iszero(val)
                push!(get!(unavailable_connections_by_ind, ind, Set()), conn)
            end
        end
    end
    ptdf_by_ind = Dict()
    for (ind, unavailable_connections) in unavailable_connections_by_ind
        ptdf_by_ind[ind] = _build_ptdf(connections, nodes, unavailable_connections)
    end
    Dict(
        (conn, n) => Dict(
            :ptdf_unfiltered => parameter_value(
                collect_indexed_values(
                    Dict(
                        ind => get(ptdf_by_ind, ind, ptdf_by_ind[:nothing])[i, j] for
                        (ind, val) in indexed_values(availability_factor(connection=conn))
                    ),
                ),
            ),
        ) for (i, conn) in enumerate(connections) for (j, n) in enumerate(nodes)
    )
end

"""
    _filter_ptdf_values(ptdf_values)

Filter the values of the `ptdf` parameter including only those with an absolute value
greater than ptdf_threshold.
"""
function _filter_ptdf_values(ptdf_values)
    comms = filter(g -> physics_type(grid=g) in (:lodf_physics, :ptdf_physics), grid())
    ptdf_threshold_with_default = if !isempty(comms)
        g = first(comms)
        threshold = ptdf_threshold(grid=g, _strict=false)
        if threshold !== nothing && !iszero(threshold)
            threshold
        else
            1e-3
        end
    else
        1e-3
    end
    Dict(
        (conn, n) => Dict(:ptdf => vals[:ptdf_unfiltered]) for
        ((conn, n), vals) in ptdf_values if !isapprox(vals[:ptdf_unfiltered](), 0; atol=ptdf_threshold_with_default)
    )
end

"""
    generate_ptdf()

Generate the `ptdf` parameter.
"""
function generate_ptdf()
    ptdf_unfiltered_values = _ptdf_unfiltered_values()
    ptdf_values = _filter_ptdf_values(ptdf_unfiltered_values)
    add_relationship_parameter_values!(ptdf_connection__node, ptdf_values)
    add_relationship_parameter_values!(ptdf_unfiltered_connection__node, ptdf_unfiltered_values)
end

"""
    generate_lodf()

Generate the `lodf` parameter.
"""
function generate_lodf()
    """
    Given a contingency connection, return a function that given the monitored connection, return the lodf.
    """
    function _lodf_fn(conn_cont)
        # NOTE: always assume that the flow goes from the first to the second node in `connection__from_node`
        # CAUTION: this assumption works only for bi-directional connections with 2 nodes as required in the lodf calculation
        n_from, n_to = connection__from_node(connection=conn_cont, direction=anything)
        denom =
            1 - (ptdf_unfiltered(connection=conn_cont, node=n_from) - ptdf_unfiltered(connection=conn_cont, node=n_to))
        is_tail = isapprox(denom, 0; atol=0.001)
        if is_tail
            conn_mon -> nothing
        else
            conn_mon ->
                (ptdf_unfiltered(connection=conn_mon, node=n_from) - ptdf_unfiltered(connection=conn_mon, node=n_to)) /
                denom
        end
    end
    lodf_values = Dict(
        (conn_cont, conn_mon) => Dict(:lodf => parameter_value(lodf_trial)) for (conn_cont, lodf_fn, tolerance) in (
            (conn_cont, _lodf_fn(conn_cont), connnection_lodf_tolerance(connection=conn_cont)) for
            conn_cont in connection(has_ptdf=true)
        ) for (conn_mon, lodf_trial) in ((conn_mon, lodf_fn(conn_mon)) for conn_mon in connection(has_ptdf=true)) if
        conn_cont !== conn_mon && lodf_trial !== nothing && !isapprox(lodf_trial, 0; atol=tolerance)
    )
    add_relationship_parameter_values!(lodf_connection__connection, lodf_values)
end

"""
    generate_ptdf_lodf()

Generate ptdf and lodf parameters-
"""
function generate_ptdf_lodf()
    generate_node_has_ptdf()
    generate_connection_has_ptdf()
    generate_connection_has_lodf()
    generate_ptdf()
    generate_lodf()
    write_ptdf_file(model=first(model())) && write_ptdfs()
    write_lodf_file(model=first(model())) && write_lodfs()
end

"""
    expand_model_default_relationships()

Generate model default `temporal_block` and `stochastic_structure` relationships for non-specified cases.
"""
function expand_model_default_relationships()
    expand_model__default_temporal_block()
    expand_model__default_stochastic_structure()
    expand_model__default_investment_temporal_block()
    expand_model__default_investment_stochastic_structure()
end

"""
    expand_model__default_investment_temporal_block()

Process the `model__default_investment_temporal_block` relationship.

If a `unit__investment_temporal_block` relationship is not defined, then create one using
`model__default_investment_temporal_block`.
"""
function expand_model__default_investment_temporal_block()
    add_relationships!(
        unit__investment_temporal_block,
        [
            (u, tb) for u in setdiff(
                unit(is_candidate=true),
                unit__investment_temporal_block(temporal_block=anything),
            ) for tb in model__default_investment_temporal_block(model=anything)
        ],
    )
    add_relationships!(
        connection__investment_temporal_block,
        [
            (conn, tb) for conn in setdiff(
                connection(is_candidate=true),
                connection__investment_temporal_block(temporal_block=anything),
            ) for tb in model__default_investment_temporal_block(model=anything)
        ],
    )
    add_relationships!(
        node__investment_temporal_block,
        [
            (n, tb) for n in setdiff(
                node(is_candidate=true),
                node__investment_temporal_block(temporal_block=anything),
            ) for tb in model__default_investment_temporal_block(model=anything)
        ],
    )
end

"""
    expand_model__default_investment_stochastic_structure()

Process the `model__default_investment_stochastic_structure` relationship.

If a `unit__investment_stochastic_structure` relationship is not defined, then create one using
`model__default_investment_stochastic_structure`.
"""
function expand_model__default_investment_stochastic_structure()
    add_relationships!(
        unit__investment_stochastic_structure,
        [
            (u, ss) for u in setdiff(
                unit(is_candidate=true),
                unit__investment_stochastic_structure(stochastic_structure=anything),
            ) for ss in model__default_investment_stochastic_structure(model=anything)
        ],
    )
    add_relationships!(
        connection__investment_stochastic_structure,
        [
            (conn, ss) for conn in setdiff(
                connection(is_candidate=true),
                connection__investment_stochastic_structure(stochastic_structure=anything),
            ) for ss in model__default_investment_stochastic_structure(model=anything)
        ],
    )
    add_relationships!(
        node__investment_stochastic_structure,
        [
            (n, ss) for n in setdiff(
                node(is_candidate=true),
                node__investment_stochastic_structure(stochastic_structure=anything),
            ) for ss in model__default_investment_stochastic_structure(model=anything)
        ],
    )
end

"""
    expand_model__default_stochastic_structure()

Expand the `model__default_stochastic_structure` relationship to all `nodes` without `node__stochastic_structure`
and `units_on` without `units_on__stochastic_structure`.
"""
function expand_model__default_stochastic_structure()
    add_relationships!(
        node__stochastic_structure,
        unique(
            (n, ss) for n in setdiff(node(), node__stochastic_structure(stochastic_structure=anything)) for
            ss in model__default_stochastic_structure(model=anything)
        ),
    )
    add_relationships!(
        units_on__stochastic_structure,
        unique(
            (u, ss) for u in setdiff(unit(), units_on__stochastic_structure(stochastic_structure=anything)) for
            ss in model__default_stochastic_structure(model=anything)
        ),
    )
end

"""
    expand_model__default_temporal_block()

Expand the `model__default_temporal_block` relationship to all `nodes` without `node__temporal_block`
and `units_on` without `units_on__temporal_block`.
"""
function expand_model__default_temporal_block()
    add_relationships!(
        node__temporal_block,
        unique(
            (n, tb) for n in setdiff(node(), node__temporal_block(temporal_block=anything)) for
            tb in model__default_temporal_block(model=anything)
        ),
    )
    add_relationships!(
        units_on__temporal_block,
        unique(
            (u, tb) for u in setdiff(unit(), units_on__temporal_block(temporal_block=anything)) for
            tb in model__default_temporal_block(model=anything)
        ),
    )
end

"""
    generate_report__output()

Generate the `report__output` relationship for all possible combinations of outputs and reports, only if no
relationship between report and output exists.
"""
function generate_report__output()
    isempty(report__output()) || return
    non_default = [:contingency_is_binding, :mga_objective]
    default_out = filter(out -> out.name ∉ non_default, output())
    add_relationships!(
        report__output,
        [(r, out) for r in report() for out in default_out],
        # FIXME: Add a parameter like is_default for output
    )
end

"""
    generate_model__report()

Generate the `report__output` relationship for all possible combinations of outputs and reports, only if no
relationship between report and output exists.
"""
function generate_model__report()
    isempty(model__report()) || return
    add_relationships!(model__report, [(m, r) for m in model() for r in report()])
end

"""
    generate_report()

Generate a default `report` object, only if no report objects exist.
"""
function generate_report()
    isempty(report()) || return
    add_objects!(report, [Object(:default_report, :report)])
end

"""
    add_required_outputs()

Add outputs that are required for calculating other outputs.
"""
function add_required_outputs()
    required_output_names = Dict(
        :connection_avg_throughflow => :connection_flow,
        :connection_avg_intact_throughflow => :connection_intact_flow,
        :contingency_is_binding => :connection_flow,
    )
    for r in report()
        new_output_names = (get(required_output_names, out.name, nothing) for out in report__output(report=r))
        new_output_names = [n for n in new_output_names if n !== nothing]
        isempty(new_output_names) && continue
        add_objects!(output, [Object(n, :output) for n in new_output_names])
        add_relationships!(report__output, [(r, output(n)) for n in new_output_names])
    end
end

"""
    generate_benders_iteration()

Create the `benders_iteration` object class. Benders cuts have the Benders iteration as an index. A new
benders iteration object is pushed on each master problem iteration.
"""
function generate_benders_iteration()
    add_object_parameter_values!(
        benders_iteration, Dict(current_bi => Dict(:sp_objective_value_bi => parameter_value(0)))
    )
end

"""
    generate_is_boundary()

Generate `is_boundary_node` and `is_boundary_connection` parameters
associated with the `node` and `connection` `ObjectClass`es respectively.
"""
function generate_is_boundary()
    add_object_parameter_defaults!(node, Dict(:is_boundary_node => parameter_value(false)))
    add_object_parameter_defaults!(connection, Dict(:is_boundary_connection => parameter_value(false)))
    for (n, g) in node__grid()
        physics_type(grid=g) in (:lodf_physics, :ptdf_physics) || continue
        has_boundary_conn = false
        for (conn, _d) in connection__from_node(node=n)
            remote_commodities = unique(
                g for (remote_n, _d) in connection__to_node(connection=conn) if remote_n != n for
                g in node__grid(node=remote_n)
            )
            if !(g in remote_commodities)
                has_boundary_conn = true
                add_object_parameter_values!(
                    connection,
                    Dict(conn => Dict(:is_boundary_connection => parameter_value(true))),
                )
            end
        end
        if has_boundary_conn
            add_object_parameter_values!(node, Dict(n => Dict(:is_boundary_node => parameter_value(true))))
        end
    end
end

"""
    generate_connection_admittance()

    Generate `connection_conductance` and `connection_susceptance` Parameters
    associated with the and `connection` `ObjectClass`. They are derived from
    resistance and reactance which the user is expected to give as input. Default
    values are set to zero.
"""
function generate_connection_admittance() 
    # Note that previously we checked that both resistance and reactance are not zero
    # in check_line_impedance().
    # conductance:
    add_object_parameter_values!(
        connection, 
        Dict(conn => Dict(:connection_conductance => 
                parameter_value(resistance(connection = conn, _default=0) /
                        (resistance(connection = conn, _default=0)^2 +
                        reactance(connection = conn, _default=0)^2 ) 
                    ) 
                ) 
                for conn in connection()      
        )
    )
    add_object_parameter_defaults!(connection, Dict(:connection_conductance => parameter_value(0.0)))
    # susceptance:
    add_object_parameter_values!(
        connection, 
        Dict(conn => Dict(:connection_susceptance => 
                parameter_value(-reactance(connection = conn, _default=0) /
                        (resistance(connection = conn, _default=0)^2 +
                        reactance(connection = conn, _default=0)^2 ) 
                    ) 
                ) 
                for conn in connection()
        )
    )
    add_object_parameter_defaults!(connection, Dict(:connection_susceptance => parameter_value(0.0)))
end

"""
    generate_default_ac_flow_tangency_points()

    Generate `ac_flow_tangency_point_theta` and `ac_flow_tangency_point_phi` parameters
    default values. The unit of these is degree.
"""
function generate_default_ac_flow_tangency_points()
    instance = first(model())
    # default values which could be adjusted to be more accurate for typical cases.
    default_tangency_points = [(0, 0)] ∪
        [(2.0, fii) for fii in 0:20:359] ∪ 
        [(4.0, fii) for fii in 0:10:359] ∪ 
        [(6.0, fii) for fii in 0:10:359] ∪ 
        [(10, fii) for fii in 0:20:359] ∪ 
        [(20, fii) for fii in 0:20:359] 

    if isnothing(ac_flow_tangency_point_theta(model=instance, _strict=false))
        theta = [x[1] for x in default_tangency_points]
        new_pvals = Dict(:ac_flow_tangency_point_theta => parameter_value(theta) )
        add_object_parameter_values!(model, Dict(instance => new_pvals))
    end
    if isnothing(ac_flow_tangency_point_phi(model=instance, _strict=false))
        phi = [x[2] for x in default_tangency_points]
        new_pvals = Dict(:ac_flow_tangency_point_phi => parameter_value(phi) )
        add_object_parameter_values!(model, Dict(instance => new_pvals))
    end
    _check(
        length(ac_flow_tangency_point_theta(model=instance)) == 
        length(ac_flow_tangency_point_phi(model=instance)), 
        "Length of `ac_flow_tangency_point_theta` must equal length of",
        "`ac_flow_tangency_point_phi`."
    )
end

function generate_unit_commitment_parameters()
    models = model()
    isempty(models) && return
    starts = [model_start(model=m) for m in models]
    instance = models[argmin(starts)]
    dur_unit = _model_duration_unit(instance)
    dur_value = parameter_value(dur_unit(1)) # Tasku: I'm guessing this is to avoid simulateous startups and shutdowns?

    for u in unit() # Tasku: `indices(online_variable_type)` is pointless overhead when there's a default value.
        unit_var_type = online_variable_type(unit=u)
        if unit_var_type in (:binary, :integer) # Tasku: `:linear` not included? Online variables seem to be omitted if possible?
            min_up = min_up_time(unit=u, _strict=false)
            min_down = min_down_time(unit=u, _strict=false)
            params_to_add = sizehint!(Dict{Symbol, ParameterValue}(), 2)
            if isnothing(min_up)
                params_to_add[:min_up_time] = dur_value
            end
            if isnothing(min_down)
                params_to_add[:min_down_time] = dur_value
            end
            if !isempty(params_to_add)
                add_object_parameter_values!(unit, Dict(u => params_to_add))
            end
        end
    end
    # Tasku: These seem to deduce when startup/shutdown/outage/online variables are needed in the formulation.
    unit_with_switched_variable_set = unique(
        Iterators.flatten((
            indices(min_up_time),
            indices(min_down_time),
            indices(start_up_cost),
            indices(shut_down_cost),
            (x.unit for x in indices(ramp_limits_startup)),
            (x.unit for x in indices(ramp_limits_shutdown)),
            (x.unit for x in indices(ramp_limits_up)),
            (x.unit for x in indices(ramp_limits_down)),
            (x.unit2 for x in indices(flow_ratio_start_flow) if flow_ratio_start_flow(; x...) != 0),
            (x.unit for x in indices(coefficient_for_units_started_up)),
            (u for (st, u) in stage__output__unit(output=output.((:units_started_up, :units_shut_down)))),
            !isempty(stage__output(output=output.((:units_started_up, :units_shut_down)))) ? unit() : (),
        )),
    )
    unit_with_out_of_service_variable_set = unique(
        Iterators.flatten((
            indices(outage_scheduled_duration),
            indices(out_of_service_count_fix),
            (u for (st, u) in stage__output__unit(output=output(:units_out_of_service))),
            !isempty(stage__output(output=output(:units_out_of_service))) ? unit() : (),
        )),
    )
    unit_with_online_variable_set = unique(
        Iterators.flatten((
            unit_with_switched_variable_set,
            unit_with_out_of_service_variable_set,
            indices(units_on_cost, unit),
            indices(units_on_non_anticipativity_time, unit),
            indices(online_count_fix, unit),
            unit(is_candidate=true),
            (x.unit for x in indices(coefficient_for_units_on)),
            (x.unit for x in indices(minimum_operating_point) if minimum_operating_point(; x...) != 0),
            (x.unit for x in indices(ramp_limits_up)),
            (x.unit for x in indices(ramp_limits_down)),
            (u for (st, u) in stage__output__unit(output=output(:units_on))),
            !isempty(stage__output(output=output(:units_on))) ? unit() : (),
            (u for u in unit() if online_variable_type(unit=u) in (:binary, :integer)), # Tasku: Again, `:linear` is omitted if possible?
        )),
    )
    unit_without_online_variable_iter = unit(online_variable_type=:none)
    unit_without_out_of_service_variable_iter = unit(outage_variable_type=:none)
    setdiff!(unit_with_switched_variable_set, unit_without_online_variable_iter)
    setdiff!(unit_with_out_of_service_variable_set, unit_without_out_of_service_variable_iter)
    setdiff!(unit_with_online_variable_set, unit_without_online_variable_iter)
    for (pname, unit_set) in (
        (:has_switched_variable, unit_with_switched_variable_set),
        (:has_out_of_service_variable, unit_with_out_of_service_variable_set),
        (:has_online_variable, unit_with_online_variable_set),
    )
        add_object_parameter_values!(unit, Dict(u => Dict(pname => parameter_value(true)) for u in unit_set))
        add_object_parameter_defaults!(unit, Dict(pname => parameter_value(false)))
    end
end

"""
    generate_starting_point()

For representative temporal blocks that are also associated to a node with state,
create an equivalent block to represent the starting point.
This is needed for constraint_node_injection and constraint_cyclic_node state.
These are separated from "regular temporal blocks" using the `is_starting_point` variable.
"""
function generate_starting_point()
    representative_blocks = Set(
        blk
        for coef_by_blk_by_start in values(_coef_by_representative_by_start_by_represented())
        for coef_by_blk in values(coef_by_blk_by_start)
        for blk in keys(coef_by_blk)
    )
    node_state_blocks = (
        blk for n in node(storage_active=true) for blkg in node__temporal_block(node=n) for blk in members(blkg)
    )
    intersect!(representative_blocks, node_state_blocks)
    block_starting_point_relationships = [
        (blk, Object(string(blk.name, "_starting_point"), :temporal_block)) for blk in representative_blocks
    ]
    starting_point_objects = last.(block_starting_point_relationships)
    for obj in starting_point_objects
        push!(obj.members, obj)
    end
    starting_point_values = Dict(
        obj => Dict(
            :has_free_start => parameter_value(false),
            :is_starting_point => parameter_value(true),
            :is_representative => parameter_value(false)
        ) for obj in starting_point_objects
    )
    add_object_parameter_values!(temporal_block, starting_point_values)
    add_relationships!(
        node__temporal_block,
        [
            (n, starting_point)
            for (blk, starting_point) in block_starting_point_relationships
            for n in node__temporal_block(temporal_block=[blk; groups(blk)])
        ]
    )
    add_relationships!(block__starting_point, block_starting_point_relationships)
end

function generate_is_representative()
    add_object_parameter_values!(
        temporal_block,
        Dict(
            blk => Dict(
                :is_representative => parameter_value(
                    representative_blocks_by_period(temporal_block=blk, _strict=false) === nothing
                )
            )
            for blk in temporal_block()
        )
    )
end

"""
    _node_has_physics(node1, phys_type)

    returns true if node1 belongs to at least one grid whose
`physics_type` equals `phys_type`.
"""
function _node_has_physics(node1, phys_type)
    any(
       physics_type(grid=grid) == phys_type
       for grid in node__grid(node=node1)
    )
end

"""
    nodes_with_physics_type(physics)

Return all nodes that belong to at least one grid whose
`physics_type` equals `physics`.
"""
function nodes_with_physics_type(phys_type)
    nodes = Set()

    for (; node, grid) in indices(node__grid)
        if physics_type(grid=grid) == phys_type
             push!(nodes, node)
        end
    end

    collect(nodes)
end
