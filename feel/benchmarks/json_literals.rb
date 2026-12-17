# frozen_string_literal: true

# Run from feel/ with ruby -Ilib benchmarks/json_literals.rb [count].
# Pass - for a JSON array of distinct expression strings on standard input.
# Change the load path to compare another checkout under the same Ruby.
require "feel"
require "objspace"

def measure(count)
  GC.start
  before = GC.stat(:total_allocated_objects)
  start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  yield
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
  allocated = GC.stat(:total_allocated_objects) - before
  { us_per_call: (elapsed * 1e6 / count).round(2), allocations_per_call: allocated.fdiv(count).round(2) }
end

texts = if ARGV.first == "-"
  JSON.parse(STDIN.read).uniq
else
  Array.new(Integer(ARGV.fetch(0, "100"))) do |index|
    records = Array.new(5) { |i| { id: i, name: "Item #{i}", tags: ["A", "B"], active: true } }
    JSON.generate({ id: index, records: records, error: nil })
  end
end

raise "Provide at least one literal" if texts.empty?
FEEL.config.expression_cache_size = texts.size
variables = { "input" => 1 }
evaluate = ->(text) { FEEL.as_json(FEEL.evaluate(text, variables: variables, warnings: [])) }

# Check each answer with the original grammar before measuring cold compilation.
texts.each_with_index do |text, index|
  original = FEEL::Parser.parse(text)
  compiled = FEEL.compile(text)
  raise "AST mismatch at #{index}" unless compiled.tree.to_ast == original.to_ast
  expected = FEEL.as_json(original.eval(FEEL::RootScope.build(variables)))
  raise "Result mismatch at #{index}" unless evaluate.call(text) == expected
end

FEEL.clear_expression_cache
cold = measure(texts.size) { texts.each { |text| FEEL.compile(text) } }
passes = 20
warm = measure(texts.size * passes) { passes.times { texts.each { |text| evaluate.call(text) } } }
GC.start
retained = ObjectSpace.memsize_of_all
FEEL.clear_expression_cache
GC.start
retained -= ObjectSpace.memsize_of_all
puts JSON.pretty_generate({
  ruby: RUBY_VERSION, json: JSON::VERSION, count: texts.size, bytes: texts.sum(&:bytesize),
  compile: cold, evaluate_as_json: warm, released_heap_bytes: retained,
})
