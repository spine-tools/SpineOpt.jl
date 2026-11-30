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

# NOTE: I see some small problem here, related to doing double work.
# For example, checking that the stochastic dags have no loops requires to generate those dags,
# but we can't generate them just for checking and then throw them away, can we?
# So I propose we do that type of checks when we actually generate the corresponding structure.
# And here, we just perform simpler checks that can be done directly on the contents of the db,
# and don't require to build any additional structures.

"""
Module-level switch: if `true`, [`_check`](@ref) issues warnings instead of throwing errors.
It is only changed by [`check_data_structure`](@ref), which restores it when done.
"""
const _WARN_INSTEAD_OF_ERROR = Ref(false)

"""
    _check(cond, err_msg)

Check the conditional `cond` and throws an error with a message `err_msg` if `cond` is `false`.
If `_WARN_INSTEAD_OF_ERROR[]` is `true`, a warning is issued instead.
"""
function _check(cond, msg_parts...)
    _WARN_INSTEAD_OF_ERROR[] ? _check_warn(cond, msg_parts...) : (cond || error(msg_parts...))
end

"""
    _check_warn(cond, err_msg)

Check the conditional `cond` and throws a warning with a message `warn_msg` if `cond` is `false`.
"""
_check_warn(cond, msg_parts...) = cond || @warn string(msg_parts...)

"""
    check_data_structure(; warn_only=false)

Check if the data structure provided from the db results in a valid model.

If `warn_only` is `true`, failed checks issue warnings instead of throwing errors.
"""
function check_data_structure(; warn_only=false)
    previous = _WARN_INSTEAD_OF_ERROR[]
    _WARN_INSTEAD_OF_ERROR[] = warn_only
    try
        check_temporal_block_object()
        check_node_object()
        check_node__temporal_block()
        check_node__stochastic_structure()
        check_unit__stochastic_structure()
        check_minimum_operating_point_unit_capacity()
        check_branching_before_rolling()
        check_parameter_values()
    finally
        _WARN_INSTEAD_OF_ERROR[] = previous
    end
end

"""
    check_model_object()

Check if at least one `model` object is defined.
"""
function check_model_object()
    _check(!isempty(model()), "`model` object not found - you need a `model` object to run SpineOpt")
end

"""
    check_temporal_block_object()

Check if at least one `temporal_block` is defined.
"""
function check_temporal_block_object()
    _check(
        !isempty(temporal_block()),
        "`temporal_block` object not found - you need at least one `temporal_block` to run SpineOpt",
    )
end

"""
    check_node_object()

Check if at least one `node` is defined.
"""
function check_node_object()
    _check(
        !isempty(node()), "`node` object not found - you need at least one `node` to run a SpineOpt Operations Model"
    )
end

"""
    check_node__temporal_block()

Check that each `node` has at least one `temporal_block` connected to it.
"""
function check_node__temporal_block()
    errors = [n for n in node() if n == members(n) && isempty(node__temporal_block(node=n))]
    _check(
        isempty(errors),
        "missing `node__temporal_block` definition ",
        "for some `node`(s): $(join(errors, ", ", " and ")) - ",
        "each `node` must be related to at least one `temporal_block`",
    )
    warnings = [n for n in node() if n != members(n) && isempty(node__temporal_block(node=n))]
    _check_warn(
        isempty(warnings),
        "missing `node__temporal_block` definition ",
        "for some `node` group(s): $(join(warnings, ", ", " and ")) - ",
        "these `node` groups will only be used for aggregation, ",
        "i.e., there will be no variables and balances associated with them",
    )
end

"""
    check_node__stochastic_structure()

Ensure there's exactly one `stochastic_structure` active per `node`.
"""
function check_node__stochastic_structure()
    errors = [n for n in node() if n == members(n) && length(node__stochastic_structure(node=n)) != 1]
    warnings = [n for n in node() if n != members(n) && length(node__stochastic_structure(node=n)) != 1]
    _check(
        isempty(errors),
        "missing or invalid `node__stochastic_structure` definition ",
        "for some `node`(s): $(join(errors, ", ", " and ")) - ",
        "each `node` must be related to one and only one `stochastic_structure`",
    )
    _check_warn(
        isempty(warnings),
        "missing or invalid `node__stochastic_structure` definition ",
        "for some `node` group(s): $(join(warnings, ", ", " and ")) - ",
        "these `node` groups will only be used for aggregation, ",
        "i.e., there will be no variables and balances associated with them",
    )
end

"""
    check_unit__stochastic_structure()

Ensure there's exactly one `stochastic_structure` active per `unit`.

"""
function check_unit__stochastic_structure()
    errors = [u for u in unit() if u == members(u) && length(units_on__stochastic_structure(unit=u)) != 1]
    _check(
        isempty(errors),
        "missing or invalid `units_on__stochastic_structure` definitions ",
        "for some `unit`(s): $(join(errors, ", ", " and ")) - ",
        "each `unit` must be related to one and only one `stochastic_structure`",
    )
end

"""
    check_minimum_operating_point_unit_capacity()

Check if every defined `minimum_operating_point` parameter has a corresponding `capacity_per_unit` parameter defined.
"""
function check_minimum_operating_point_unit_capacity()
    error_indices = [
        (u, n, d)
        for (u, n, d) in indices(minimum_operating_point)
        if capacity_per_unit(unit=u, node=n, direction=d) === nothing
    ]
    _check(
        isempty(error_indices),
        "missing `capacity_per_unit` value for indices: $(join(error_indices, ", ", " and ")) - ",
        "`capacity_per_unit` must be specified where `minimum_operating_point` is",
    )
end

"""
    check_branching_before_rolling()

Check that no `stochastic_structure` branches before `roll_forward`.
"""
function check_branching_before_rolling()
    for m in model()
        rf = roll_forward(model=m, i=1, _strict=false)
        isnothing(rf) && continue
        t0 = model_start(model=m)
        for (ss, scen) in indices(stochastic_scenario_end)
            scen_end = stochastic_scenario_end(stochastic_structure=ss, stochastic_scenario=scen)
            cond = isnothing(scen_end) || (t0 + scen_end >= t0 + rf)
            _check(
                cond,
                "invalid branching of `stochastic_structure` $ss before `model` $m rolls - ",
                "please make sure that `stochastic_scenario_end` for `stochastic_scenario` $scen ",
                "is larger than `roll_forward` for `model` $m"
            )
        end
    end
end

function check_parameter_values()
    check_model_start_smaller_than_end()
    check_operating_points()
    check_ramp_parameters()
    check_node_connection_acflow_consistency()
    check_connection_acflow_tofrom_consistency()
    check_connection_acflow_direction_consistency()
    check_node_grids_consistency()
    check_capability_curve_consistency()
    check_line_AC_investments()
    check_line_impedance()
end

function check_model_start_smaller_than_end()
    for m in indices(model_start)
        _check(model_start(model=m) <= model_end(model=m), "The model start for $m is greater than the model end")
    end
end

function check_operating_points()
    error_indices = [
        (u, n, d)
        for (u, n, d) in indices(minimum_operating_point)
        if !(0 <= minimum_operating_point(unit=u, node=n, direction=d) <= 1)
    ]
    _check(
        isempty(error_indices),
        "minimum operating point has to be between 0 and 1 for $(join(error_indices, ", ", " and ")) "
    )
end

function check_ramp_parameters()
    for param in (ramp_limits_up, ramp_limits_down, ramp_limits_startup, ramp_limits_shutdown)
        # value between 0 and 1
        error_indices = [(u, n, d) for (u, n, d) in indices(param) if !(0 < param(unit=u, node=n, direction=d) <= 1)]
        _check(
            isempty(error_indices), "$param has to be between 0 (excl) and 1 for $(join(error_indices, ", ", " and ")) "
        )
    end
    # ramp_limits_startup >= minimum_operating_point
    # ramp_limits_shutdown >= minimum_operating_point
    for param in (ramp_limits_startup, ramp_limits_shutdown)
        # value greater than minimum_operating_point
        error_indices = [
            (u, n, d)
            for (u, n, d) in intersect(indices(minimum_operating_point), indices(param))
            if minimum_operating_point(unit=u, node=n, direction=d) > param(unit=u, node=n, direction=d)
        ]
        _check(
            isempty(error_indices),
            "$param must be greater or equal than minimum_operating_point for $(join(error_indices, ", ", " and ")) "
        )
    end
    # ramp_limits_startup <= minimum_operating_point + ramp_limits_up
    _check_startup_ramp_consistency()
    # ramp_limits_shutdown <= minimum_operating_point + ramp_limits_down
    _check_shutdown_ramp_consistency()
end

function _check_startup_ramp_consistency()
    relevant_indices = union(indices(ramp_limits_startup), indices(ramp_limits_up), indices(minimum_operating_point))
    error_indices = [
        (u, n, d) for (u, n, d) in relevant_indices 
        if ramp_limits_startup(unit=u, node=n, direction=d, _default=1) >
        minimum_operating_point(unit=u, node=n, direction=d, _default=0) + ramp_limits_up(unit=u, node=n, direction=d, _default=1)
    ]
    _check(
        isempty(error_indices),
        "ramp_limits_startup must be smaller or equal to minimum_operating_point + ramp_limits_up for $(join(error_indices, ", ", " and "))"
    )
end

function _check_shutdown_ramp_consistency()
    relevant_indices = union(indices(ramp_limits_shutdown), indices(ramp_limits_down), indices(minimum_operating_point))
    error_indices = [
        (u, n, d) for (u, n, d) in relevant_indices 
        if ramp_limits_shutdown(unit=u, node=n, direction=d, _default=1) >
        minimum_operating_point(unit=u, node=n, direction=d, _default=0) + ramp_limits_down(unit=u, node=n, direction=d, _default=1)
    ]
    _check(
        isempty(error_indices),
        "ramp_limits_shutdown must be smaller or equal to minimum_operating_point + ramp_limits_down for $(join(error_indices, ", ", " and "))"
    )
end

"""
    check_node_connection_acflow_consistency()

Check that each `node` in AC flow connections has `has_acflow` set.
`has_acflow` parameter is set in preprocess_data_structure.jl based on 
grid configuration.
"""
function check_node_connection_acflow_consistency()
    n0 = unique(
            vcat(
                [n1 for (c, n1, n2) in indices(connection_has_ac_flow)
                    if connection_has_ac_flow( connection=c, node1=n1, node2=n2) == true],
                [n2 for (c, n1, n2) in indices(connection_has_ac_flow)
                    if connection_has_ac_flow( connection=c, node1=n1, node2=n2) == true]
        )
    )
    error_indices = [n for n in n0 if has_acflow(node=n) == false]
    _check(
        isempty(error_indices),
        "Missing grid definition ",
        "for some `node` group(s): $(join(error_indices, ", ", " and ")) - ",
        "these `nodes` have been used as end points in AC flow connections ",
        "but they don't have associated AC grid.",
    )
end

"""
    Check that connection__from_node and connection__to_node has been set for AC connections.
"""
function check_connection_acflow_tofrom_consistency()
    error_indices = []
    for (conn, n1, n2) in connection__node__node()
        if connection_has_ac_flow(connection=conn, node1=n1, node2=n2) == true 
            if (connection=conn, node=n1, direction=direction(:from_node)) ∉ 
                connection__from_node()
                push!(error_indices, (conn,n1))
            end
            if (connection=conn, node=n2, direction=direction(:to_node)) ∉ 
                connection__to_node()
                push!(error_indices, (conn,n2))
            end
        end
    end 
    _check(
        isempty(error_indices),
        "Missing connection__from_node and connection__to_node definitions ",
        "for AC lines: $(join(error_indices, ", ", " and "))"
    )
end

"""
    Checks that parallel connections have the same direction.
"""
function check_connection_acflow_direction_consistency()
    error_indices = []
    for (conn, n1, n2) in connection__node__node()
        if connection_has_ac_flow(connection=conn, node1=n1, node2=n2) == true 
            for (cb, nb1, nb2) in connection__node__node(node1=n2, node2=n1, _compact=false)
                if connection_has_ac_flow(connection=cb, node1=nb1, node2=nb2) == true 
                    push!(error_indices, (n1,n2))
                end
            end
        end
    end 
    _check(
        isempty(error_indices),
        "Conflicting AC flow direction definitions ",
        "for node pairs: $(join(error_indices, ", ", " and "))"
    )
end


"""
    check_grid_node_relationships()

Check that the possible `grids` related to `nodes` have a unique physics_type.
"""
function check_node_grids_consistency()
    physics_types_by_node = Dict()
    error_indices = []

    for rel in node__grid()
        n = rel.node
        g = rel.grid
        push!(get!(physics_types_by_node, n, Set()),  physics_type(grid=g))
    end
    for (n, phys_types) in physics_types_by_node
        if length(phys_types) > 1 
            push!(error_indices, n)
        end
    end

    _check(
        isempty(error_indices),
        "found inconsistent grid physics for $(join(error_indices, ", ", " and "))"
    )
end

function check_capability_curve_consistency()
    error_indices = []

    for ind in indices(pq_capability_curve_constant)
        _check(pq_capability_curve_P_coef(;ind...) isa Vector, 
            "Type of `pq_capability_curve_P_coef` should be an array.")
        _check(pq_capability_curve_constant(;ind...) isa Vector, 
            "Type of `pq_capability_curve_constant` should be an array.")
        _check(
            length(pq_capability_curve_P_coef(;ind...)) == 
            length(pq_capability_curve_constant(;ind...)), 
            "Length of `pq_capability_curve_P_coef` must equal length of",
            "`pq_capability_curve_constant`."
        )
    end 
end

function check_line_AC_investments()
    error_indices = []
    for (conn, n1, n2) in connection__node__node()
        if connection_has_ac_flow(connection=conn, node1=n1, node2=n2) == true && 
            is_candidate(connection=conn)
            if  investment_variable_type(connection=conn) in [:linear]
                push!(error_indices, conn)
            end
        end
    end 
    _check(
        isempty(error_indices),
        "Linear investments are not supported when investing in AC lines: $(join(error_indices, ", ", " and "))"
    )
end

"""
    Checks that zero impedance connections don't exist.
"""
function check_line_impedance()
    error_indices = []
    for (conn, n1, n2) in connection__node__node()
        if connection_has_ac_flow(connection=conn, node1=n1, node2=n2) == true 
            if resistance(connection=conn, _default=0) == 0 && reactance(connection=conn, _default=0) == 0
                    push!(error_indices, (conn))
            end
        end
    end 
    _check(
        isempty(error_indices),
        "Zero impedance connections found: $(join(error_indices, ", ", " and "))"
    )
end