# frozen_string_literal: true

require "test_helper"

module BPMN
  describe "Multi-instance variable scopes" do
    let(:source) { fixture_source("iteration_scopes.bpmn") }
    let(:variables) do
      {
        "orders" => [{"key" => "A"}, {"key" => "B"}],
        "lines" => [{"key" => "A", "id" => 11}, {"key" => "B", "id" => 21}, {"key" => "A", "id" => 12}],
        "visited" => [], "loopCounter" => 91, "summary" => "parent"
      }
    end
    let(:summaries) do
      [
        {"key" => "A", "count" => 2, "index" => 1, "route" => [
          {"order" => 1, "position" => 1, "id" => 11}, {"order" => 1, "position" => 2, "id" => 12}
        ]},
        {"key" => "B", "count" => 1, "index" => 2, "route" => [{"order" => 2, "position" => 1, "id" => 21}]}
      ]
    end

    it "filters the original list in each iteration and restores both counters across waits" do
      context = BPMN.new(source)
      root = context.start(variables: variables)
      _(root.child_by_step_id("Orders").local_variables).must_be_empty

      # A snapshot written before the fix could carry a filtered list on
      # the body itself. The next order still needs the full parent list.
      root.child_by_step_id("Orders").local_variables["lines"] = []

      3.times do
        root = context.restore(root.serialize)
        order = root.child_by_step_id("Orders").multi_instance_instances.last
        point = order.child_by_step_id("Points").multi_instance_instances.last
        point.run
      end

      _(root.completed?).must_equal true
      _(root.variables).must_equal variables.merge("visited" => %w[A B], "summaries" => summaries)
    end

    it "maps parallel outputs once per instance and collects them in input order" do
      root = BPMN.new(source.sub('isSequential="true"', 'isSequential="false"')).start(variables: variables)
      orders = root.child_by_step_id("Orders").multi_instance_instances
      orders.reverse_each do |order|
        points = order.child_by_step_id("Points")
        order.local_variables.fetch("lineCount").times { points.multi_instance_instances.last.run }
      end

      _(root.completed?).must_equal true
      _(root.variables).must_equal variables.merge("visited" => %w[B A], "summaries" => summaries)
    end

    it "exports each mapped result once without an output collection" do
      xml = source.sub(' outputCollection="summaries" outputElement="=summary"', '')
      root = BPMN.new(xml).start(variables: variables)
      3.times do
        order = root.child_by_step_id("Orders").multi_instance_instances.last
        order.child_by_step_id("Points").multi_instance_instances.last.run
      end
      _(root.variables).must_equal variables.merge("visited" => %w[A B], "summary" => summaries.last)
    end

    it "skips both mappings on an empty body and exports an empty collection" do
      empty = variables.merge("orders" => [])
      root = BPMN.new(source).start(variables: empty)
      _(root.child_by_step_id("Orders").local_variables).must_be_empty
      _(root.variables).must_equal empty.merge("summaries" => [])
    end
  end
end
