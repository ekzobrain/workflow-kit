# Expressions

Expressions are evaluated at execution time to make decisions. They are frequently used to conditionally take a sequence flow but can also be used to determine a value dynamically (for example which process to call from a CallActivity). This engine supports FEEL expressions or JSONLogic.

[Try Feel](https://nikku.github.io/feel-playground) | 
[Try JSONLogic](https://jsonlogic.com/play.html)

Required Expressions:
- Sequence flow on an exclusive gateway: condition
- Message catch event/receive task (not yet implemented) 
- Multi-instance activity: input collection, output element
- Input/output variable mappings: source

Optional Expressions (conditions can be used in place of a static value):
- Call activity: process id
- Timer catch event: timer definition (not yet implemented) 
- Message catch event/receive task: message name (not yet implemented) 
- Service task: job type, job retries (not yet implemented) 

An attribute value starting with `=` is a FEEL expression. Other values are static. By default
`BPMN.new`, `BPMN.restore` and `BPMN.processes_from_xml` validate the sources and compile
executable expressions when reading a definition. An invalid expression raises
`BPMN::SyntaxError` (a `FEEL::SyntaxError`) with the element and attribute.

```ruby
BPMN.new(xml)
# => BPMN::SyntaxError: Invalid expression in conditionExpression of element "Flow_High": "=total >"
#    error.element_id # => "Flow_High", error.attribute # => "conditionExpression"
```

This covers sequence flow conditions, scripts, input/output mapping sources, multi-instance input collections and output elements, called process and decision ids, and the Zeebe attributes that accept expressions (assignee, candidate groups and users, form external reference, message correlation key, job type and retries, due and follow-up dates).

Note: sequence flows allow a script instead of an expression. This should only be used when a util function is needed.

## Publishing and reusing a version

Hosts that publish immutable versions can split the work across two stages.

```ruby
# At publication, validate the original sources and target paths.
metadata = BPMN::Definitions.from_xml(xml, mode: :validate)

# Once per resident version, prepare an immutable graph for execution.
processes = BPMN::Definitions.from_xml(xml, mode: :runtime).processes
root = BPMN::Context.new(processes: processes).start(variables: variables)
restored = BPMN::Context.new(processes: processes).restore(JSON.parse(root.to_json))
```

Keep the processes in a bounded cache and create a fresh context for each execution or
restore. Read a dynamic call target from `execution.called_process_id`. Each execution
resolves it in its own scope.

An input or output mapping block compiles to one FEEL context. Earlier fields are in
scope for later sources. Dotted targets create nested contexts. A repeated target
uses the last assignment. Validation checks every source, including overwritten ones.

For lenient evaluation, set `BPMN.config.mapping_warning` to a callable that receives
a `BPMN::MappingWarning`. Alternatively, pass `warnings: []` as a second argument to
the mapping expression's `evaluate` method. A raised `FEEL::EvaluationError` becomes
a `BPMN::MappingError`, which is a subclass of that error. Both expose `element_id`,
`mapping` (`:input` or `:output`), `target` and `source` alongside the FEEL diagnostic.
The position refers to the combined context without its leading `=`. If FEEL supplies
no source position the target and source are nil. Locating the source never replays
the expression. Avoid logging source text, messages or values that may contain secrets.

## Sequence Flow

A sequence flow represents the transition in a process from one step to another. Sequence flows can specify conditions that are checked to determine if the path should be taken.
