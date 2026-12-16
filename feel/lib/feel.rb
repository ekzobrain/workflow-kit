# frozen_string_literal: true

require_relative "feel/version"

require "bigdecimal"
require "date"
require "json"
require "set"
require "time"
require "tzinfo"

# Special handling because this gem causes lots of Ruby warnings about
# formatting.
verbose, $VERBOSE = $VERBOSE, nil
require "treetop"
$VERBOSE = verbose

require "feel/errors"
require "feel/diagnostics"
require "feel/configuration"
require "feel/expression_cache"
require "feel/scope"
require "feel/function"
require "feel/duration"
require "feel/values"
require "feel/range"
require "feel/temporal"
require "feel/types"
require "feel/nodes"
require "feel/compiler"
require "feel/ast"
require "feel/ast_generator"
require "feel/ast_analyzer"
require "feel/parser"
require "feel/runtime_tree"

Dir[File.join(__dir__, "feel/builtins/*.rb")].sort.each { |file| require file }
require "feel/literal_expression"
require "feel/unary_tests"
require "feel/serialization"

module FEEL
  # Evaluates an expression with the given variables. The parsed expression is
  # cached (see FEEL.compile), so evaluating the same text again is cheap.
  #
  # With `strict: true` (default: `config.strict`), an expression that can't
  # be computed raises FEEL::EvaluationError instead of returning null (see
  # FEEL::Diagnostics for the reasons). With a `warnings:` array, the reasons
  # of the null results are added to it as FEEL::Warning.
  def self.evaluate(expression_text, variables: {}, strict: nil, warnings: nil)
    expression = compile(expression_text)
    return expression.evaluate(variables) if strict.nil? && warnings.nil?

    expression.evaluate(variables, strict: strict, warnings: warnings)
  end

  # Evaluates unary tests against an input value. The parsed tests are cached
  # (see FEEL.compile_test).
  def self.test(input, unary_tests_text, variables: {}, strict: nil, warnings: nil)
    unary_tests = compile_test(unary_tests_text)
    return unary_tests.test(input, variables) if strict.nil? && warnings.nil?

    unary_tests.test(input, variables, strict: strict, warnings: warnings)
  end

  # Parses an expression once and returns a reusable FEEL::LiteralExpression
  # that can be evaluated many times with different variables:
  #
  #   expression = FEEL.compile("a + b")
  #   expression.evaluate(a: 1, b: 2) # => 3
  #   expression.evaluate(a: 5, b: 6) # => 11
  #
  # Compiled expressions are cached by text (LRU, see
  # `config.expression_cache_size`) and are safe to share between threads.
  # Raises FEEL::SyntaxError if the expression is not valid.
  def self.compile(expression_text)
    expression = expression_cache.fetch(expression_text) do
      LiteralExpression.new(text: expression_text).tap { |expression| expression.compile! if expression.valid? }
    end
    raise SyntaxError, "Expression is not valid: #{expression_text}" unless expression.valid?

    expression
  end

  # Parses unary tests once and returns a reusable FEEL::UnaryTests, cached
  # like FEEL.compile. Raises FEEL::SyntaxError if the tests are not valid.
  def self.compile_test(unary_tests_text)
    unary_tests = unary_tests_cache.fetch(unary_tests_text) do
      UnaryTests.new(text: unary_tests_text).tap { |unary_tests| unary_tests.compile! if unary_tests.valid? }
    end
    raise SyntaxError, "Unary tests are not valid: #{unary_tests_text}" unless unary_tests.valid?

    unary_tests
  end

  def self.expression_cache
    @expression_cache ||= ExpressionCache.new(config.expression_cache_size)
  end

  def self.unary_tests_cache
    @unary_tests_cache ||= ExpressionCache.new(config.expression_cache_size)
  end

  # The parsed trees, shared by all the expressions (and unary tests) with the
  # same text: e.g. the expressions of DMN definitions loaded again are not
  # parsed again. Same size as the expression cache.
  def self.tree_cache
    @tree_cache ||= ExpressionCache.new(config.expression_cache_size)
  end

  def self.unary_tests_tree_cache
    @unary_tests_tree_cache ||= ExpressionCache.new(config.expression_cache_size)
  end

  def self.clear_expression_cache
    expression_cache.clear
    unary_tests_cache.clear
    tree_cache.clear
    unary_tests_tree_cache.clear
  end

  def self.config
    @config ||= Configuration.new
  end

  def self.configure
    yield(config)
  end
end
