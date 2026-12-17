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

    it "loads JSON objects and lists without invoking the grammar and shares the cached root" do
      skip "Strict duplicate key handling needs json 3" if JSON::VERSION.to_i < 3

      texts = [
        %q({"данные": [true, false, null, {"code": "A-12", "id": 1234567890123456789012345}]}),
        %q([0.1234567890123456789, 1.0, 3.5, 1e2, 1e-2, {}, []]),
        "{}", "[]",
      ]
      calls = 0
      trace = TracePoint.new(:call) { |event| calls += 1 if event.self == Parser && event.method_id == :parse }
      expressions = trace.enable { texts.map { |text| FEEL.compile(text) } }
      _(calls).must_equal 0
      expressions.each do |expression|
        tree = expression.tree
        reference = Parser.parse(expression.text)
        _(tree).must_be_kind_of Root
        _(tree.expr).must_be_kind_of RuntimeTree::Constant
        _(tree.interval).must_equal reference.interval
        _(tree.expr.interval).must_equal reference.expr.interval
        _(tree.to_ast).must_equal reference.to_ast
        _(expression.evaluate).must_equal Numbers.normalize(reference.eval)
        _(LiteralExpression.new(text: " #{expression.text} ").tree).must_be_same_as tree
      end
      _(expressions[1].evaluate.map(&:class)).must_equal [BigDecimal, Integer, Float, Integer, Float, Hash, Array]
    end

    it "isolates mutable results, including strings, without exposing the frozen literal" do
      text = %q({"items":[{"name":"first"}]})
      expression = FEEL.compile(text)
      stored = expression.tree.expr.value
      _([stored, stored["items"], stored["items"].first, stored["items"].first["name"]].all?(&:frozen?)).must_equal true
      warnings = []
      first = expression.evaluate({}, strict: true, warnings: warnings)
      first["items"].first["name"] << "!"
      first["items"].first["added"] = true
      first["items"] << {}
      first.clear
      _(FEEL.evaluate(text, variables: { items: [] })).must_equal JSON.parse(text)
      _(warnings).must_be_empty
      _ { expression.evaluate({}, bogus: true) }.must_raise ArgumentError
    end

    it "keeps FEEL syntax, negative number ASTs, escapes and duplicate key diagnostics" do
      variables = { n: 2, "?" => 2 }
      [
        %q({"x": -2}), %q([ -0.5, {"n": -1}]), %q({"path":"a\/b"}), %q({"x": n + 1}),
        %q({"list": [1, 2], "n": list[1]}), %q([1..3]), %q({unquoted: "ok"}), %q({"x":1,}),
        %q([1, /* comment */ 2]), %q({a: [0.1, 0.2], total: sum(a)}),
      ].each do |text|
        reference = Parser.parse(text)
        _(FEEL::AST.from_text(text)).must_equal reference.to_ast, text
        _(FEEL.evaluate(text, variables: variables)).must_equal Numbers.normalize(reference.eval(RootScope.build(variables))), text
      end
      duplicate = %q({"nested":{"key":1,"key":2}})
      warnings = []
      _(FEEL.evaluate(duplicate, warnings: warnings)).must_equal({ "nested" => nil })
      _(warnings.map(&:reason)).must_equal [:duplicate_key]
      _ { FEEL.evaluate(duplicate, strict: true) }.must_raise EvaluationError
      _ { FEEL.compile(%q({"x":1+})) }.must_raise SyntaxError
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
