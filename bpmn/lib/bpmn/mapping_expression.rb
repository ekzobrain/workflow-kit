# frozen_string_literal: true

module BPMN
  # Positions refer to the combined FEEL text without its leading "=".
  # Keep the original FEEL diagnostic as well as the BPMN source location.
  MappingWarning = Struct.new(:element_id, :mapping, :target, :source,
    :reason, :message, :expression, :position, keyword_init: true)

  class MappingError < FEEL::EvaluationError
    attr_reader :element_id, :mapping, :target, :source

    def initialize(error, location)
      @element_id, @mapping, @target, @source = location.values_at(:element_id, :mapping, :target, :source)
      super("zeebe:#{mapping} #{target.inspect} on #{element_id.inspect}: #{error.message}",
        reason: error.reason, expression: error.expression, position: error.position)
    end
  end

  # Each mapping block is one FEEL context. Later fields can refer to earlier
  # ones. Rendering the tree also records which source owns each range, even
  # for identical expressions, nested targets and reordered sibling fields.
  class MappingExpression < Expression
    def self.validate!(element, direction, parameters)
      return if parameters.empty?

      tree = {}
      parameters.each do |parameter|
        target = parameter.target.to_s
        label = "zeebe:#{direction} source (target #{target.inspect})"
        Expression.validate!(parameter.source, element: element, attribute: label)

        parts = target.split(".", -1)
        if parts.empty? || parts.any?(&:blank?)
          raise InvalidDefinitionError, "Invalid zeebe:#{direction} target #{target.inspect} on #{element.id.inspect}"
        end
        leaf = parts.pop
        node = parts.reduce(tree) do |branch, key|
          break if branch[key].is_a?(Zeebe::Parameter)
          branch[key] ||= {}
        end
        # A repeated target keeps its last source, as in the runtime renderer.
        # Only a scalar vs context collision makes the path ambiguous.
        if !node || node[leaf].is_a?(Hash)
          raise InvalidDefinitionError, "Conflicting zeebe:#{direction} target #{target.inspect} on #{element.id.inspect}"
        end
        node[leaf] = parameter
      end
    end

    def initialize(element, direction, parameters)
      @element_id = element.id
      @direction = direction
      @sources = {}
      tree = {}
      parameters.each do |parameter|
        segments = parameter.target.to_s.split(".")
        leaf = segments[0...-1].reduce(tree) { |node, key| node[key] ||= {} }
        leaf[segments.last] = parameter
      end
      text = render(tree, +"")
      super("=" + text, element: element, attribute: "zeebe:#{direction}")
    end

    # Diagnostics belong to this invocation. Never store them on a shared step
    # or replay a mapping to find an error (it may call now() or uuid()).
    def evaluate(variables = {}, options = nil)
      listener = BPMN.config.mapping_warning
      return super(variables) unless listener || options

      warnings = [] if listener || options&.[](:warnings)
      @feel.evaluate(variables, strict: options&.[](:strict), warnings: warnings)
    rescue FEEL::EvaluationError => error
      raise MappingError.new(error, location(error.position))
    ensure
      warnings&.each do |warning|
        diagnostic = MappingWarning.new(**warning.to_h, **location(warning.position))
        options[:warnings] << diagnostic if options&.[](:warnings)
        listener&.call(diagnostic)
      end
    end

    private

    def location(position)
      parameter = @sources.find { |range, _| range.cover?(position.begin) }&.last if position
      { element_id: @element_id, mapping: @direction, target: parameter&.target, source: parameter&.source }
    end

    def render(tree, text)
      text << "{"
      tree.each_with_index do |(key, value), index|
        text << ", " unless index.zero?
        text << feel_string(key) << ": "
        if value.is_a?(Hash)
          render(value, text)
        elsif value.source.to_s.start_with?("=")
          text << "("
          start = text.length
          text << value.source.delete_prefix("=")
          @sources[start...text.length] = value
          text << "\n)" # end a trailing FEEL line comment before the closing parenthesis
        else
          text << feel_string(value.source.to_s)
        end
      end
      text << "}"
    end

    def feel_string(text)
      FEEL::AST.to_text({ type: "string", value: text.to_s })
    end
  end
end
