# Event Definitions

Event definitions futher describe the behavior of an event.

## Error Event Definition

Throw a BPMN error on the execution of the failed activity. For example,
`task.throw_error("ICDC18", variables: { "errorCode" => "ICDC18" })` returns the
boundary execution that caught the error, or `nil` if it was unhandled.

The engine looks at boundaries attached to that particular execution, then
walks out through its enclosing activities. On each activity, an exact,
case-sensitive `errorCode` match takes precedence over a catch-all. A local
catch-all takes precedence over any handler on an enclosing activity.
The error's `name` is for display only.

An empty `<bpmn:errorEventDefinition/>` catches any BPMN error. The same
applies when `errorRef` points to a declared error without an `errorCode`.
Every explicit reference must resolve. An error end event in an executable
process must reference an error with a code.

## Message Event Definition

## Terminate Event Definition

## Timer Event Definition

Timer events are events which are triggered by a bpmn:TimerEventDefinition. They can be used as start event, intermediate event or boundary events. Boundary events can be interrupting or not. Timers are configured using an ISO 8601 time format.

### Time Duration

Specify how long the timer should run before it's fired. These are specified as ISO 8601 durations.

Example (timer will expire in 4 days):

```xml
<bpmn:timerEventDefinition>
  <bpmn:timeDuration>P4D</bpmn:timeDuration>
</bpmn:timerEventDefinition>
```

[source](../lib/bpmn/event_definition.rb) | [tests](../test/bpmn/event_definition_test.rb)
