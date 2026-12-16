# frozen_string_literal: true

require "test_helper"

module FEEL
  describe "cached FEEL runtime" do
    before { FEEL.clear_expression_cache }

    it "keeps semantic operands without retaining the grammar or the parser's last result" do
      expression, parser = Thread.new do
        [FEEL.compile("if qty > 0 then amount / qty else 0"), Thread.current[:feel_parser]]
      end.value
      _(expression.tree.elements).must_be_nil
      _(parser).must_be_nil
      _(expression.evaluate(amount: 8, qty: 2)).must_equal 4
      _(expression.tree.to_ast).must_equal Parser.new.parse(expression.text).to_ast
    end

    it "stores a nested literal as data and returns independent mutable results" do
      text = %q({labels: ({"A": "Alpha", "B": ["Beta", null, 2.5, true, {n: 4}]}), chosen: labels.A, total: x + 1})
      expression = FEEL.compile(text)
      original = Parser.new.parse(text)
      _(expression.tree.to_ast).must_equal original.to_ast
      _(expression.tree.expr.entries.first.value).must_be_kind_of RuntimeTree::Constant
      ast = expression.tree.to_ast
      ast[:entries].first[:value][:entries].first[:value][:value] << "!"
      _(expression.tree.to_ast).must_equal original.to_ast
      result = expression.evaluate(x: 1)
      result["labels"]["A"] << "!"
      result["labels"]["B"][0] << "!"
      result["labels"]["B"].last["n"] = 9
      _(expression.evaluate(x: 2)).must_equal Numbers.normalize(original.eval(RootScope.build(x: 2)))
    end

    it "preserves diagnostics, existence checks and evaluation order" do
      text = 'if is defined(a.b) then a.b else [{x: 1}][1].missing'
      compiled = FEEL.compile(text)
      warnings = []
      error = _ { compiled.evaluate({}, strict: true, warnings: warnings) }.must_raise EvaluationError
      _(error.expression).must_equal "[{x: 1}][1].missing"
      _(text[error.position]).must_equal error.expression
      _(warnings.map(&:reason)).must_equal [:unknown_variable, :no_context_entry]

      calls = 0
      FEEL.config.functions = { probe: -> { calls += 1 } }
      duplicate = FEEL.compile("{a: probe(), a: probe()}")
      _(calls).must_equal 0
      _(duplicate.evaluate).must_be_nil
      _(calls).must_equal 1
      _ { FEEL.evaluate("{a: 1, a: 2}", strict: true) }.must_raise EvaluationError
    end
  end
end
