# FEEL

A light-weight FEEL expression evaluator ruby gem.

This gem implements a subset of FEEL (Friendly Enough Expression Language) as defined in the [DMN 1.3 specification](https://www.omg.org/spec/DMN/1.3/PDF) with some additional extensions.

FEEL expressions are parsed into an abstract syntax tree (AST) and then evaluated in a context. The context is a hash of variables and functions to be resolved inside the expression.

Expressions are safe and side-effect free. They are deterministic, except for the functions that return the current time (`now()`, `today()`) or random values (the Camunda extensions `random number()` and `uuid()`). They are ideal for capturing business logic for storage in a database or embedded in DMN, BPMN, or Form documents for execution in a workflow engine.

This project was inspired by these excellent libraries:

- [feelin](https://github.com/nikku/feelin)
- [dmn-eval-js](https://github.com/mineko-io/dmn-eval-js)

## Usage

To evaluate an expression:

```ruby
FEEL.evaluate('"👋 Hello " + name', variables: { name: "World" })
# => "👋 Hello World"
```

A slightly more complex example:

```ruby
variables = {
  person: {
    name: "Eric",
    age: 59,
  }
}
FEEL.evaluate('if person.age >= 18 then "adult" else "minor"', variables:)
# => "adult"
```

Strict mode raises an exception if an expression can't be computed, e.g. if it references a variable that is not defined in the context (see [Strict mode and warnings](#strict-mode-and-warnings)).

```ruby
FEEL.configure do |config|
  config.strict = true
end

LiteralExpression.new(text: "person.agx").evaluate({ "person": { "name": "Bob", "age": 32 } })
# => raises EvaluationError("Identifier person.agx not found. Did you mean person.age?")
```

Calling a built-in function:

```ruby
FEEL.evaluate('sum([1, 2, 3])')
# => 6
```

Calling a user-defined function:

```ruby
FEEL.config.functions = {
  "reverse": ->(s) { s.reverse }
}
FEEL.evaluate('reverse("Hello World!")')
# => "!dlroW olleH"
```

Iterating, filtering and testing lists:

```ruby
FEEL.evaluate("for i in 1..3 return i * i")
# => [1, 4, 9]

FEEL.evaluate("some order in orders satisfies order.total > 100", variables: { orders: [{ total: 50 }, { total: 150 }] })
# => true

FEEL.evaluate("orders[total > 100].id", variables: { orders: [{ id: 1, total: 50 }, { id: 2, total: 150 }] })
# => [2]

FEEL.evaluate("[1, 2, 3][-1]")
# => 3
```

Boolean logic (with three-valued semantics for `null`), `between`, `in` and `instance of`:

```ruby
FEEL.evaluate("age >= 18 and country in (\"NL\", \"BE\")", variables: { age: 21, country: "NL" })
# => true

FEEL.evaluate("score between 1 and 10 or score = null", variables: { score: 5 })
# => true

FEEL.evaluate("x instance of number", variables: { x: 42 })
# => true
```

Defining functions:

```ruby
FEEL.evaluate("{ square: function(x) x * x, result: square(4) }.result")
# => 16

FEEL.evaluate("sort([3, 1, 2], function(x, y) x > y)")
# => [3, 2, 1]

FEEL.evaluate("{ sub: function(a, b) a - b }.sub(b: 1, a: 5)")
# => 4
```

Comments:

```ruby
FEEL.evaluate(<<~FEEL)
  /* compute the total */
  price * quantity // without taxes
FEEL
```

Names can't contain whitespace or reserved words (`and`, `or`, `in`, `then`, ...) unless they are escaped with backticks, e.g. `` `first name` ``. Names with whitespace are allowed for function names, parameter names and context keys.

To evaluate a unary tests:

```ruby
FEEL.test(3, '<= 10, > 50'))
# => true
```

```ruby
FEEL.test("Eric", '"Bob", "Holly", "Eric"')
# => true
```

A unary test can also be any expression. If it uses the input value `?`, the result of the expression is the result of the test. Otherwise, the test passes if the expression evaluates to `true`, to a list that contains the input value or to a value equal to the input value:

```ruby
FEEL.test("Garbage cart pickup", 'starts with(?, "Garbage")')
# => true

FEEL.test(5, "? > limit and odd(?)", variables: { limit: 3 })
# => true

FEEL.test("NL", "countries", variables: { countries: ["NL", "BE"] })
# => true
```

To get a list of variables or functions used in an expression:

```ruby
LiteralExpression.new(text: 'person.first_name + " " + person.last_name').variable_names
# => ["person.age, person.last_name"]
```

```ruby
LiteralExpression.new(text: 'sum([1, 2, 3])').function_names
# => ["sum"]
```

```ruby
UnaryTests.new(text: '> speed - speed_limit').variable_names
# => ["speed, speed_limit"]
```

### Errors

All errors raised by the gem are subclasses of `FEEL::Error`:

| Error | Raised when |
|---|---|
| `FEEL::SyntaxError` | an expression or unary tests text is not valid |
| `FEEL::EvaluationError` | in strict mode: an expression can't be computed (see below; otherwise the result is null) |
| `FEEL::SerializationError` | a value can't be serialized or deserialized (`FEEL.serialize` / `FEEL.deserialize`) |

```ruby
begin
  FEEL.evaluate(text, variables: variables)
rescue FEEL::Error => e
  # ...
end
```

Failures of built-in or custom functions (Ruby procs) result in null, as in FEEL.

### Strict mode and warnings

As in FEEL, an expression that can't be computed results in null. In strict mode it raises `FEEL::EvaluationError` instead: null then comes only from null (null propagates, e.g. `price * qty` with `qty` null is null) or from where FEEL defines null as the result of valid arguments (e.g. `max([])`, `get value(context, "absent")`, `list[5]`).

```ruby
FEEL.evaluate("name + 1", variables: { name: "abc" })                # => nil
FEEL.evaluate("name + 1", variables: { name: "abc" }, strict: true)  # => FEEL::EvaluationError
FEEL.compile("a + 1").evaluate({ a: "x" }, strict: true)              # => FEEL::EvaluationError
FEEL.test("a", "< 10", strict: true)                                  # => FEEL::EvaluationError
```

`strict:` defaults to `config.strict`, and applies to everything evaluated in the expression (filters, `for`, `some` / `every`, contexts, functions defined in FEEL, custom functions). The error tells why (`reason`) and which part of the expression failed (`expression`, `position` in the text):

```ruby
rescue FEEL::EvaluationError => e
  e.message     # => "Can't add \"abc\" and 1"
  e.reason      # => :type_mismatch
  e.expression  # => "name + 1"
  e.position    # => 0...8
```

| Reason | Example |
|---|---|
| `:unknown_variable` | `missing + 1` |
| `:no_context_entry` | `customer.missing`, `{a: 1}.b` |
| `:unknown_function` | `nope(1)` |
| `:arguments` (number or names) | `substring("abc")`, `(function(x) x)(y: 1)` |
| `:type_mismatch` | `name + 1`, `price > name`, `name and true`, `if name then 1 else 2`, `for x in 10 return x`, `10[1]` |
| `:invalid_argument` (built-in function) | `upper case(10)`, `date("2026-13-45")`, `number("abc")`, `matches("a", "[")` |
| `:division_by_zero` | `price / 0`, `modulo(price, 0)` |
| `:not_a_context` (no such property) | `name.x` with a string, `[1, 2].a`, `date("2020-01-01").hour` |
| `:assertion` | `assert(x, x > 0)` |
| `:function_failure` (a custom function raised, see `cause`) | `my function(1)` |

A missing variable or context entry is not an error where its existence is checked: compared with `null` (`customer.name = null`, `customer.name != null`), in `is defined(customer.name)` and `get or else(customer.name, "")`.

With a `warnings:` array, the reasons of the null results are collected as `FEEL::Warning` (`reason`, `message`, `expression`, `position`), in both modes, like the suppressed failures of Camunda's FEEL engine. They also include `:null_operand` (a null operand or argument, never raised):

```ruby
warnings = []
FEEL.evaluate("price * qty + discount", variables: { price: 10, qty: nil }, warnings: warnings) # => nil
warnings.map(&:reason) # => [:null_operand, :unknown_variable, :null_operand]
```

### Compiling and caching expressions

Parsing an expression is much more expensive than evaluating it. `FEEL.compile` parses an expression once and returns an object that can be evaluated many times with different variables:

```ruby
expression = FEEL.compile("a + b")
expression.evaluate(a: 1, b: 2)   # => 3
expression.evaluate(a: 10, b: 20) # => 30

tests = FEEL.compile_test("< 10, > 50")
tests.test(5)  # => true
tests.test(20) # => false
```

`FEEL.evaluate` and `FEEL.test` use the same cache, so repeatedly evaluating the same text is cheap too. The cache is a thread-safe LRU cache keyed by the expression text; compiled expressions can be shared between threads. Its size is configurable (`0` disables it):

```ruby
FEEL.configure do |config|
  config.expression_cache_size = 10_000 # default: 1_000
end

FEEL.clear_expression_cache
```

Parsed trees are also shared by all the `FEEL::LiteralExpression` / `FEEL::UnaryTests` objects with the same text (e.g. the expressions of DMN definitions loaded again), and `compile!` parses and compiles an expression object up front (raising `FEEL::SyntaxError` if it isn't valid) instead of on its first evaluation.

The cache keeps a compact tree of operands and source spans for evaluation and diagnostics. Temporary grammar nodes and the parser's memo table can be collected once parsing finishes. Lists and contexts containing only literal data are stored as values. Each evaluation gets independent containers and mutable strings. References, function calls and duplicate keys still follow the normal evaluation order and diagnostic rules. Use `FEEL::AST.from_text` for the public tree format.

With json 3, plain JSON objects and arrays can skip the grammar. Expressions with escapes, duplicate keys or negative numbers go through the FEEL parser to preserve their meaning and diagnostics. A constant at the root needs no variable scope or compiled closures. FEEL normalizes its numbers once when building the cache entry.

A compiled expression doesn't depend on the variables. Names with whitespace or operators (e.g. `` `first name` ``, `` `a+b` ``) must be escaped with backticks, so `a+b` always means an addition, whatever the context contains.

A bare name reads a variable. For example, `log` evaluates to null when no variable has that name.
A call such as `log(1)` checks for a callable variable, then a custom function (`config.functions`),
then a built-in function. A list named `log` can therefore coexist with the numeric function.
When a FEEL function invokes a parameter, it can also receive a function by name, as in
`(function(f) f(-5))(abs)`.

Benchmarks of small expressions are in `benchmarks/evaluate.rb`:

```bash
bundle exec ruby benchmarks/evaluate.rb
```

### Abstract syntax tree

`FEEL::AST.from_text` returns the abstract syntax tree of an expression (or of unary tests with `unary_tests: true`), e.g. to translate it into another language. The tree is made of plain Hashes (symbol keys) with a `type`; whitespace, comments and parentheses are dropped, and literal values are ready to use:

```ruby
FEEL::AST.from_text('age >= 18 and status in ("A", "B")')
# => { type: "conjunction", operands: [
#      { type: "comparison", operator: ">=", left: { type: "name", path: ["age"] }, right: { type: "number", value: 18 } },
#      { type: "in", value: { type: "name", path: ["status"] }, tests: [{ type: "string", value: "A" }, { type: "string", value: "B" }] }
#    ] }

FEEL::AST.from_text('< 10, [20..30)', unary_tests: true)
# => { type: "unary tests", tests: [
#      { type: "unary comparison", operator: "<", value: { type: "number", value: 10 } },
#      { type: "range", start: { type: "number", value: 20 }, end: { type: "number", value: 30 }, start_included: true, end_included: false }
#    ] }
```

It raises `FEEL::SyntaxError` for invalid input and returns a new tree on each call. Node types:

| Type | Keys | Example |
| --- | --- | --- |
| `number` | `value` (Integer or Float) | `1.5` |
| `string` | `value` | `"abc"` |
| `boolean` | `value` | `true` |
| `null` | | `null` |
| `temporal` | `text`, `value` (Date, Time, FEEL::Duration…, nil if invalid) | `@"2020-01-01"` |
| `name` | `path` (names of a qualified name) | `person.address.city` |
| `input` | | `?` |
| `path` | `value`, `property` | `a[1].b` |
| `filter` | `value`, `filter` | `items[price > 10]` |
| `arithmetic` | `operator` (`+ - * / **`), `left`, `right` | `a + b * 2` |
| `negation` | `value` | `-x` |
| `comparison` | `operator` (`= != < <= > >=`), `left`, `right` | `a != 1` |
| `between` | `value`, `low`, `high` | `x between 1 and 10` |
| `in` | `value`, `tests` (unary tests) | `x in (1, 2)` |
| `instance of` | `value`, `of` (type name) | `x instance of number` |
| `conjunction`, `disjunction` | `operands` | `a and b and c` |
| `if` | `condition`, `then`, `else` | `if a then 1 else 2` |
| `for` | `iterations` (`[{ name:, in: }]`), `return` | `for i in 1..3 return i * 2` |
| `some`, `every` | `iterations`, `satisfies` | `some x in l satisfies x > 1` |
| `function call` | `name`, `arguments` or `named_arguments` (`[{ name:, value: }]`), `path` for a qualified name (`a.b(x)`: name `"a.b"`, path `["a", "b"]`) | `substring(string: s, start position: 2)` |
| `invocation` | `function` (an expression), `arguments` or `named_arguments` | `(function(x) x)(1)` |
| `function definition` | `parameters` (`[{ name:, type: }]`), `body` | `function(a: number, b) a + b` |
| `list` | `items` | `[1, 2]` |
| `context` | `entries` (`[{ key:, value: }]`) | `{a: 1, "b c": 2}` |
| `range` | `start`, `end` (nil if unbounded), `start_included`, `end_included` | `[1..10)`, `1..3` in a for expression, `< 5` as a function argument |
| `unary tests` | `tests` | `< 10, "A"` (unary tests only) |
| `not` | `tests` | `not(1, 2)` (unary tests only) |
| `any` | | `-` (unary tests only) |
| `unary comparison` | `operator` (`< <= > >=`), `value` | `< 10` |

A unary test that is an expression (e.g. `"A"` or `? > 1` in `x in ("A", ? > 1)`) is represented by the expression itself: the input matches it if it is equal to its value, contained in its value (list or range), or, for an expression with `?`, if it is true.

`FEEL::AST.walk` yields each node of a tree (parents first), and `FEEL::AST.transform` rebuilds a tree bottom-up with the result of the block for each node:

```ruby
FEEL::AST.walk(FEEL::AST.from_text("a.b > c")).select { |node| node[:type] == "name" }.map { |node| node[:path] }
# => [["a", "b"], ["c"]]

FEEL::AST.transform(FEEL::AST.from_text("a + 1")) do |node|
  node[:type] == "name" ? node.merge(path: ["input", *node[:path]]) : node
end
# => the tree of "input.a + 1"
```

`FEEL::AST.variables` and `FEEL::AST.functions` return what an expression depends on, following the scoping rules of FEEL: names bound in the expression (iteration variables and `partial`, function parameters, context entries, `item` and the entries of filtered contexts) are not dependencies, and neither are the functions defined in the expression. Variables are paths, e.g. to check them against a data model; `builtins: false` leaves out the built-in functions:

```ruby
ast = FEEL::AST.from_text("for item in order.items return decimal(item.price * `unit count`, 2) + fee(item)")
FEEL::AST.variables(ast)                    # => [["order", "items"], ["unit count"]]
FEEL::AST.functions(ast)                    # => ["decimal", "fee"]
FEEL::AST.functions(ast, builtins: false)   # => ["fee"]

expression = FEEL.compile("if `my var` > 0 then person.age else 0")
expression.named_variables # => ["my var", "person.age"]
expression.named_functions # => []
```

A name called as a function (`f(x)`) may also be a variable holding a function; it is returned as a function. In a filter, a name may be an entry of the filtered contexts (`orders[total > 100]`): it is only known for a list of context literals, otherwise it is returned as a variable.

`FEEL::AST.to_text` does the opposite: it builds the text of an expression or unary tests from a tree, e.g. one translated from another language. Trees with string keys (e.g. read from JSON) are accepted too:

```ruby
FEEL::AST.to_text({ type: "conjunction", operands: [
  { type: "comparison", operator: ">=", left: { type: "name", path: ["age"] }, right: { type: "number", value: 18 } },
  { type: "in", value: { type: "name", path: ["status"] }, tests: [{ type: "string", value: "A" }, { type: "string", value: "B" }] }
] })
# => 'age >= 18 and status in ("A", "B")'

FEEL::AST.to_text(FEEL::AST.from_text("<10,[1..2]", unary_tests: true)) # => "< 10, [1..2]"
```

The text is canonical (`FEEL::AST.from_text(FEEL::AST.to_text(ast)) == ast` for any tree returned by `FEEL::AST.from_text`): parentheses are added only where the precedence requires them, names are escaped with backticks if need be (`` `first name` ``, `` `a-b` ``), strings are escaped, and numbers are written without exponent (a negative number as a negation, e.g. `-5`). A `temporal` node needs either a `text` or a `value` (Date, Time, FEEL::Duration…). In a node, `type` of a function definition parameter, `key` of a context entry (`null`) and `start` or `end` of a range (unbounded) are optional. An invalid tree (unknown type, missing key, operator, a name that can't be written in FEEL…) raises `FEEL::AST::Error`.

## Supported Features

### Data Types

- [x] Boolean (true, false)
- [x] Number (integer, decimal, exponent: `1.5e3`)
- [x] String (single and double quoted)
- [x] Date, Time, Duration (ISO 8601)
- [x] List (array)
- [x] Context (hash)
- [x] Range (`[1..10]`, `(< 5)`, also as values: `x in [1..10]`, `[1..10] instance of range<number>`)

### Expressions

- [x] Literal
- [x] Path
- [x] Arithmetic
- [x] Comparison
- [x] Function Invocation
- [x] Positional Parameters
- [x] Named Parameters
- [x] If Expression
- [x] For Expression
- [x] Quantified Expression (`some`, `every`)
- [x] Filter Expression
- [x] Disjunction
- [x] Conjunction
- [x] Between
- [x] In
- [x] Instance Of (also structured types: `list<number>`, `range<date>`, `context<name: string, age: number>`, `function<number> -> Any`)
- [x] Function Definition

### Unary Tests

- [x] Comparison (`< 5`, `= 5`, `!= 5`)
- [x] Interval/Range (inclusive and exclusive)
- [x] Disjunction
- [x] Negation
- [x] Expression

### Built-in Functions

The built-in functions of the DMN 1.5 standard:

- [x] Conversion: `string`, `number`
- [x] Boolean: `not`, `is`
- [x] String: `substring`, `substring before`, `substring after`, `string length`, `upper case`, `lower case`, `contains`, `starts with`, `ends with`, `matches`, `replace`, `split`
- [x] Numeric: `decimal`, `floor`, `ceiling`, `round up`, `round down`, `round half up`, `round half down`, `abs`, `modulo`, `sqrt`, `log`, `exp`, `odd`, `even`
- [x] List: `list contains`, `count`, `min`, `max`, `sum`, `product`, `mean`, `median`, `stddev`, `mode`, `and`, `all`, `or`, `any`, `sublist`, `append`, `concatenate`, `insert before`, `remove`, `list replace`, `reverse`, `index of`, `union`, `distinct values`, `flatten`, `sort`, `string join`
- [x] Context: `get value`, `get entries`, `context put`, `context merge`, `context`
- [x] Temporal: `date`, `time`, `date and time`, `duration`, `years and months duration`, `now`, `today`, `day of week`, `day of year`, `week of year`, `month of year`
- [x] Range: `range`, `before`, `after`, `meets`, `met by`, `overlaps`, `overlaps before`, `overlaps after`, `finishes`, `finished by`, `includes`, `during`, `starts`, `started by`, `coincides`

#### Camunda extensions

These functions are not part of the DMN standard. They are extensions of [Camunda](https://docs.camunda.io/docs/components/modeler/feel/builtin-functions/feel-built-in-functions-introduction/) (feel-scala), supported for compatibility with expressions written for Camunda / Zeebe (`strip` is kept for compatibility with earlier versions of this gem, see `trim`):

- Conversion: `from json`, `to json`
- Boolean: `is defined`, `get or else`, `assert`
- String: `extract`, `trim`, `strip`, `uuid`, `to base64`, `from base64`, `is blank`
- Numeric: `random number`
- List: `duplicate values`, `is empty`, `partition`
- Context: `put`, `put all`
- Temporal: `last day of month`

They are enabled by default and can be disabled to allow only standard functions (they then evaluate to null, or raise `FEEL::EvaluationError` in strict mode):

```ruby
FEEL.configure do |config|
  config.camunda_extensions = false
end
```

### Values

FEEL values are represented by these Ruby values (the results of `FEEL.evaluate`):

| FEEL | Ruby |
|---|---|
| number | `Integer`, `Float` or `BigDecimal` (see below) |
| string, boolean, null | `String`, `true`/`false`, `nil` |
| list, context | `Array`, `Hash` (String keys) |
| date | `Date` |
| time | `FEEL::LocalTime` (no offset), `FEEL::ZonedTime` (with offset or zone id) |
| date and time | `FEEL::LocalDateTime` (no offset), `Time` (with offset), `Time` with a `TZInfo::Timezone` as zone (with zone id, e.g. `@Europe/Berlin`) |
| years and months duration, days and time duration | `FEEL::Duration` |
| range | `FEEL::Range` |
| function | `FEEL::Function`, `Proc` |

Variables can be given as these values or as other Ruby values: `DateTime`, and, if the application uses ActiveSupport, `ActiveSupport::TimeWithZone`, `ActiveSupport::Duration` and `HashWithIndifferentAccess`. Hash keys can be Strings or Symbols. The results of an evaluation can be passed as variables to the next one.

Numbers are decimals (`BigDecimal`):

- Addition, subtraction and multiplication are exact, with as many digits as needed. This differs on purpose from DMN, whose numbers (IEEE 754 decimal128) round every operation to 34 significant digits: there is no silent rounding, and the results are the same as with SQL `DECIMAL` arithmetic (e.g. in computed columns).
- A quotient is rounded to 34 significant digits, half to even, as in decimal128 (e.g. `1 / 3` is `0.3333333333333333333333333333333333`). The rounding doesn't depend on `BigDecimal.mode`.
- A result is returned as an `Integer` if it is integral, as a `Float` if the Float has exactly the same value (e.g. `0.3`, `1.5`), otherwise as a `BigDecimal`, so that no precision is lost:

```ruby
FEEL.evaluate("0.1 + 0.2") # => 0.3 (Float)
FEEL.evaluate("10 / 4")    # => 2.5 (Float)
FEEL.evaluate("1 / 3")     # => 0.3333333333333333333333333333333333e0 (BigDecimal)
```

Code that handles the results should accept any `Numeric` (rather than check for `Float`). Note that the json gem writes a `BigDecimal` as a string (`"0.333…e0"`); `FEEL.to_json` writes all numbers as JSON numbers with all their digits.

`FEEL::Duration` can be created and converted in Ruby:

```ruby
FEEL::Duration.parse("P1Y2M")         # => #<FEEL::Duration P1Y2M>
FEEL::Duration.hours(26).to_s          # => "P1DT2H"
FEEL::Duration.days(1).to_active_support # => 1 day (requires ActiveSupport)
```

`now()` and `today()` use the zone `config.time_zone` (e.g. `"Europe/Berlin"`). If it is not set, `Time.zone` of ActiveSupport is used if available, else the system zone.

Dates and date-times use the proleptic Gregorian calendar, like ISO 8601, XML Schema and the Java implementations of FEEL (e.g. `date("1582-10-10")` is valid, `date("1500-02-29")` is not), whereas Ruby's `Date` is Julian before 1582-10-15 by default. A `Date` passed as a variable is read with its year, month and day; dates are returned as Gregorian `Date`s (`Date#start` is `Date::GREGORIAN`).

### JSON and serialization

`FEEL.to_json` (and `FEEL.as_json`) converts a value to plain JSON, with temporal values as ISO 8601 strings, like the FEEL function `to json()`. The FEEL value classes also implement `to_json`. The types are lost, and a date and time with a zone id is given with its offset (e.g. `2020-07-01T10:30:00+02:00`), since ISO 8601 has no notation for zone ids:

```ruby
result = FEEL.evaluate('{due: date("2020-01-01"), wait: duration("P2D")}')
FEEL.to_json(result) # => '{"due":"2020-01-01","wait":"P2D"}'
```

`FEEL.serialize` and `FEEL.deserialize` keep the types. Values that JSON can't represent are tagged with the key `"$feel"`, so they can be stored (e.g. as the state of a process) and restored to be used in the next evaluation:

```ruby
data = FEEL.serialize(result)
# => {"due"=>{"$feel"=>"date", "value"=>"2020-01-01"}, "wait"=>{"$feel"=>"duration", "value"=>"P2D"}}
variables = FEEL.deserialize(data.to_json)
FEEL.evaluate("due + wait", variables: variables) # => #<Date: 2020-01-03>
```

| FEEL type | Serialized |
|---|---|
| date | `{"$feel": "date", "value": "2020-01-01"}` |
| time | `{"$feel": "time", "value": "10:30:00+01:00", "zone": "Europe/Paris"}` (`zone` only for a zone id) |
| date and time | `{"$feel": "date and time", "value": "2020-07-01T10:30:00@Europe/Berlin", "offset": "+02:00"}` (`offset` only for a zone id) |
| durations | `{"$feel": "duration", "value": "P1Y2M"}` |
| number that a Float can't represent exactly | `{"$feel": "number", "value": "0.3333333333333333333333333333333333"}` |
| range | `{"$feel": "range", "start": ..., "end": ..., "start included": true, "end included": false}` |

A context that contains the key `"$feel"` itself is escaped as `{"$feel": "context", "value": {...}}`. Functions can't be serialized (`FEEL::SerializationError`).

### Compatibility

The behavior is verified against the test suite of [feel-scala](https://github.com/camunda/feel-scala) (Camunda), which is ported to `test/feel/interpreter` and `test/feel/builtin`. Only the cases specific to the JVM API (value mappers, Java beans, script engine) are not applicable.

It is also checked against the [DMN TCK](https://github.com/dmn-tck/tck) (compliance levels 2 and 3, the decision models are translated to FEEL by a runner in `test/tck`): 3280 of the 3407 test cases pass. Most of the others need DMN features outside of FEEL (item definitions, typed decisions, decision services, imports, Java functions), a few differ from feel-scala on purpose (where feel-scala's tests define the behavior). See `test/tck/README.md` and `test/tck/expected_failures.txt`.

### Comments

- [x] Single-line
- [x] Multi-line

## Installation

Execute:

```bash
$ bundle add "feel"
```

Or install it directly:

```bash
$ gem install feel
```

The gem doesn't depend on Rails or ActiveSupport. Time zones use the [tzinfo](https://github.com/tzinfo/tzinfo) gem and the zone database of the system; on systems without one (e.g. Windows), also add the `tzinfo-data` gem.

### Setup

```bash
$ git clone ...
$ bin/setup
$ cd feel
$ bin/rake
$ bin/guard
```

## Development

```bash
$ bundle exec rake          # unit tests, interoperability tests and the DMN TCK
$ bundle exec rake test     # unit tests
$ bundle exec rake tck      # the DMN TCK, compared with test/tck/expected_failures.txt
$ bundle exec rake tck:accept  # accepts the current TCK results as expected
```

[Treetop Doumentation](https://cjheath.github.io/treetop/syntactic_recognition.html) is a good place to start learning about Treetop.

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).

Developed by [Connected Bits](http://www.connectedbits.com)
