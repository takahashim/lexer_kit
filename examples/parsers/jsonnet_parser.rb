#!/usr/bin/env ruby
# frozen_string_literal: true

# Minimal Jsonnet parser/evaluator built on top of the LexerKit Jsonnet lexer.
# このサンプルは Jsonnet のほんの一部だけをサポートします。
# - サポート: 数値/文字列/true/false/null、text block (|||)、配列/オブジェクト、local 宣言、if/then/else、
#            配列/オブジェクトの内包表記、オブジェクトマージ/フィールド修飾子 (+, +:, ::, +::)、
#            関数定義/呼び出し(デフォルト引数あり)、二項演算 (||, &&, ==, !=, <, <=, >, >=, +, -, *, /, %)
#
# 使い方:
#   # 事前に jsonnet lexer を .lkt1 にコンパイルするか、下のコードが自動でコンパイルします
#   ruby examples/parsers/jsonnet_parser.rb samples/example.jsonnet
#   # 結果は JSON として pretty print されます

require "json"
require_relative "../../lib/lexer_kit"

JSONNET_DSL_PATH = File.expand_path("../languages/jsonnet.rb", __dir__)
JSONNET_LEXER = LexerKit::CLI.load_builder(JSONNET_DSL_PATH).compile

class JsonnetParseError < StandardError; end

Token = Struct.new(:name, :text, :offset)
ObjectValue = Struct.new(:fields, :hidden, :merge_ops)
LocalBinding = Struct.new(:node, :value, :evaluating)
FunctionValue = Struct.new(:params, :defaults, :body, :env)

class JsonnetParser # rubocop:disable Metrics/ClassLength
  PRECEDENCE = {
    LOGICAL_OR: 1,
    LOGICAL_AND: 2,
    EQUALS: 3,
    NOT_EQUALS: 3,
    LESS_THAN: 4,
    LESS_EQUAL: 4,
    GREATER_THAN: 4,
    GREATER_EQUAL: 4,
    PLUS: 5,
    MINUS: 5,
    ASTERISK: 6,
    SLASH: 6,
    PERCENT: 6
  }.freeze

  def initialize(lexer = JSONNET_LEXER)
    @lexer = lexer
  end

  def evaluate(input, filename: nil)
    @filename = filename
    @base_dir = filename ? File.dirname(File.expand_path(filename)) : Dir.pwd
    tokenize(input)
    @env_stack = [{}]
    @self_stack = [nil]
    @super_stack = [nil]
    value = parse_program
    expect(:EOF)
    materialize(eval_node(value))
  end

  private

  def tokenize(input)
    unless LexerKit.native?
      raise JsonnetParseError, "native extension not loaded; run `bundle exec rake compile` and use `ruby -Ilib`"
    end

    @tokens = []
    @lexer.load_native!
    @lexer.lowlevel_each(input) do |tok, start, len|
      name = @lexer.token_name(tok)
      text = input.byteslice(start, len)
      @tokens << Token.new(name, text, start)
    end
    @tokens << Token.new(:EOF, "", input.bytesize)
    @index = 0
  end

  def parse_program
    locals = []
    locals << parse_local while match?(:local)
    node(:program, locals: locals, expr: parse_expression)
  end

  def parse_local
    advance # local
    name = expect(:IDENT).text
    expect(:ASSIGN)
    expr = parse_expression
    expect(:SEMICOLON)
    node(:local, name: name, expr: expr)
  end

  def parse_local_expr
    locals = []
    loop do
      name = expect(:IDENT).text
      expect(:ASSIGN)
      expr = parse_expression
      expect(:SEMICOLON)
      locals << node(:local, name: name, expr: expr)
      break unless match?(:local)

      advance
    end
    node(:local_expr, locals: locals, expr: parse_expression)
  end

  def parse_expression(min_prec = 0)
    left = parse_prefix

    while (tok = current) && PRECEDENCE.key?(tok.name) && PRECEDENCE[tok.name] >= min_prec
      op = advance
      right = parse_expression(PRECEDENCE[op.name] + 1)
      left = node(:binary, op: op.name, left: left, right: right)
    end

    left
  end

  def parse_prefix
    tok = advance
    case tok.name
    when :PLUS
      node(:unary, op: :PLUS, expr: parse_expression(7))
    when :MINUS
      node(:unary, op: :MINUS, expr: parse_expression(7))
    when :BANG
      node(:unary, op: :BANG, expr: parse_expression(7))
    when :tailstrict
      node(:tailstrict, expr: parse_expression(7))
    else
      parse_postfix(parse_primary(tok))
    end
  end

  def parse_primary(tok)
    case tok.name
    when :LPAREN
      value = parse_expression
      expect(:RPAREN)
      value
    when :if
      cond = parse_expression
      expect(:then)
      then_expr = parse_expression
      expect(:else)
      else_expr = parse_expression
      node(:if, cond: cond, then_expr: then_expr, else_expr: else_expr)
    when :function
      parse_function
    when :local
      parse_local_expr
    when :assert
      cond = parse_expression
      message = if match?(:COLON)
                  advance
                  parse_expression
                end
      expect(:SEMICOLON)
      expr = parse_expression
      node(:assert, cond: cond, message: message, expr: expr)
    when :error
      node(:error, expr: parse_expression(7))
    when :import
      node(:import, expr: parse_expression(7))
    when :importstr
      node(:importstr, expr: parse_expression(7))
    when :STRING
      node(:literal, value: decode_string(tok.text))
    when :TEXT_BLOCK
      node(:literal, value: decode_text_block(tok.text, trim_final_newline: false))
    when :TEXT_BLOCK_TRIM
      node(:literal, value: decode_text_block(tok.text, trim_final_newline: true))
    when :VERBATIM_STRING
      node(:literal, value: decode_verbatim_string(tok.text))
    when :NUMBER
      node(:literal, value: decode_number(tok.text))
    when :true
      node(:literal, value: true)
    when :false
      node(:literal, value: false)
    when :null
      node(:literal, value: nil)
    when :self
      node(:self)
    when :super
      node(:super)
    when :IDENT
      node(:ident, name: tok.text)
    when :LBRACKET
      parse_array
    when :LBRACE
      parse_object
    else
      raise JsonnetParseError, "unexpected token #{tok.name} at #{tok.offset}"
    end
  end

  def parse_postfix(expr)
    loop do
      if match?(:LPAREN)
        expr = node(:call, callee: expr, args: parse_call_args)
      elsif match?(:DOT)
        advance
        name = expect(:IDENT).text
        expr = node(:field, object: expr, name: name)
      elsif match?(:LBRACKET)
        advance
        index_expr = parse_expression
        expect(:RBRACKET)
        expr = node(:index, object: expr, index: index_expr)
      else
        break
      end
    end
    expr
  end

  def parse_function
    expect(:LPAREN)
    params = []
    defaults = {}
    unless match?(:RPAREN)
      loop do
        name = expect(:IDENT).text
        if match?(:ASSIGN)
          advance
          defaults[name] = parse_expression
        end
        params << name
        break unless match?(:COMMA)

        advance
        break if match?(:RPAREN)
      end
    end
    expect(:RPAREN)
    body = parse_expression
    node(:function, params: params, defaults: defaults, body: body)
  end

  def parse_call_args
    expect(:LPAREN)
    args = []
    unless match?(:RPAREN)
      loop do
        args << parse_expression
        break unless match?(:COMMA)

        advance
        break if match?(:RPAREN)
      end
    end
    expect(:RPAREN)
    args
  end

  def parse_array
    if match?(:RBRACKET)
      advance
      return node(:array, elements: [])
    end

    elements = []
    first = parse_expression
    if match?(:for)
      clauses = parse_comprehension_clauses
      expect(:RBRACKET)
      return node(:array_comprehension, expr: first, clauses: clauses)
    end

    elements << first
    until match?(:RBRACKET)
      raise JsonnetParseError, "expected ',' or ']' at #{current&.offset}" unless match?(:COMMA)

      advance
      break if match?(:RBRACKET)

      elements << parse_expression
    end
    expect(:RBRACKET)
    node(:array, elements: elements)
  end

  def parse_object
    if match?(:RBRACE)
      advance
      return node(:object, fields: [])
    end

    fields = []
    key_node, value_node, op = parse_object_field
    if match?(:for)
      clauses = parse_comprehension_clauses
      expect(:RBRACE)
      return node(:object_comprehension, key: key_node, value: value_node, op: op, clauses: clauses)
    end

    fields << [key_node, value_node, op]
    until match?(:RBRACE)
      raise JsonnetParseError, "expected ',' or '}' at #{current&.offset}" unless match?(:COMMA)

      advance
      break if match?(:RBRACE)

      key_node, value_node, op = parse_object_field
      fields << [key_node, value_node, op]
    end
    expect(:RBRACE)
    node(:object, fields: fields)
  end

  def parse_object_field
    if match?(:LBRACKET)
      advance
      key_expr = parse_expression
      expect(:RBRACKET)
      op = parse_object_field_op
      return [key_expr, parse_expression, op]
    end

    key_token = current
    key = case key_token.name
          when :STRING
            decode_string(advance.text)
          when :IDENT
            advance.text
          else
            raise JsonnetParseError, "expected object field name at #{key_token.offset}"
          end
    op = parse_object_field_op
    [node(:literal, value: key), parse_expression, op]
  end

  def parse_object_field_op
    if match?(:PLUS_DOUBLE_COLON)
      advance
      :plus_double_colon
    elsif match?(:PLUS_COLON)
      advance
      :plus_colon
    elsif match?(:DOUBLE_COLON)
      advance
      :double_colon
    elsif match?(:COLON)
      advance
      :colon
    else
      raise JsonnetParseError, "expected object field separator at #{current&.offset}"
    end
  end

  def parse_comprehension_clauses
    clauses = []
    while match?(:for, :if)
      if match?(:for)
        advance
        name = expect(:IDENT).text
        expect(:in)
        expr = parse_expression
        clauses << { type: :for, name: name, expr: expr }
      else
        advance
        clauses << { type: :if, expr: parse_expression }
      end
    end
    clauses
  end

  def decode_string(text)
    # STRING token contains content without quotes
    # Escape sequences like \n, \", \\ are still present
    # Escape unescaped double quotes for JSON.parse, unescape \'
    inner = text.gsub('"', '\\"').gsub("\\'", "'")
    JSON.parse("\"#{inner}\"")
  end

  def decode_verbatim_string(text)
    # VERBATIM_STRING token contains content without quotes
    # Escape sequences: "" -> " or '' -> '
    # The escape was used to prevent close, so we just unescape it
    text.gsub('""', '"').gsub("''", "'")
  end

  def decode_text_block(text, trim_final_newline:)
    body = text.dup
    line_ending = body.include?("\r\n") ? "\r\n" : "\n"

    if body.start_with?(line_ending)
      body = body.byteslice(line_ending.bytesize, body.bytesize - line_ending.bytesize)
    end

    lines = []
    idx = 0
    while idx < body.bytesize
      pos = body.index(line_ending, idx) || body.bytesize
      line = body.byteslice(idx, pos - idx)
      has_newline = pos < body.bytesize
      lines << [line, has_newline]
      idx = has_newline ? (pos + line_ending.bytesize) : pos
    end

    indent = nil
    lines.each do |line, _|
      next if line.empty?

      whitespace = line[/\A[ \t]+/]
      if whitespace.nil? || whitespace.empty?
        raise JsonnetParseError, "text block line must start with indentation"
      end

      indent = whitespace
      break
    end

    if indent && !indent.empty?
      lines.map! do |line, has_newline|
        if line.empty?
          [line, has_newline]
        elsif line.start_with?(indent)
          [line.byteslice(indent.bytesize, line.bytesize - indent.bytesize), has_newline]
        else
          raise JsonnetParseError, "text block line does not match indentation"
        end
      end
    end

    result = lines.map { |line, has_newline| line + (has_newline ? line_ending : "") }.join
    result = result.gsub(/^([ \t]*)\|\|\|\|/, "\\1|||")

    if trim_final_newline && result.end_with?(line_ending)
      result = result.byteslice(0, result.bytesize - line_ending.bytesize)
    end

    result
  end

  def decode_number(text)
    if text.match?(/[.eE]/)
      text.to_f
    else
      text.to_i
    end
  end

  def eval_node(node) # rubocop:disable Metrics/MethodLength
    case node[:type]
    when :program
      node[:locals].each do |local|
        env_set_node(local[:name], local[:expr])
      end
      eval_node(node[:expr])
    when :local
      env_set_node(node[:name], node[:expr])
      nil
    when :local_expr
      env_push
      node[:locals].each do |local|
        env_set_node(local[:name], local[:expr])
      end
      value = eval_node(node[:expr])
      env_pop
      value
    when :literal
      node[:value]
    when :ident
      env_get(node[:name])
    when :self
      current_self
    when :super
      current_super
    when :function
      FunctionValue.new(node[:params], node[:defaults], node[:body], capture_env)
    when :unary
      value = eval_node(node[:expr])
      case node[:op]
      when :PLUS then +value
      when :MINUS then -value
      when :BANG then !truthy?(value)
      else
        raise JsonnetParseError, "unsupported unary #{node[:op]}"
      end
    when :tailstrict
      eval_node(node[:expr])
    when :assert
      condition = eval_node(node[:cond])
      if truthy?(condition)
        eval_node(node[:expr])
      else
        message = node[:message] ? eval_node(node[:message]) : "assertion failed"
        raise JsonnetParseError, message.to_s
      end
    when :error
      message = eval_node(node[:expr])
      raise JsonnetParseError, message.to_s
    when :import
      path = eval_import_path(node[:expr])
      evaluate_import(path)
    when :importstr
      path = eval_import_path(node[:expr])
      File.read(path)
    when :binary
      left = eval_node(node[:left])
      right = if node[:op] == :PLUS && object_value?(left)
                with_super(coerce_object(left)) { eval_node(node[:right]) }
              else
                eval_node(node[:right])
              end
      case node[:op]
      when :PLUS then apply_plus(left, right)
      when :MINUS then left - right
      when :ASTERISK then left * right
      when :SLASH then left / right
      when :PERCENT then left % right
      when :LOGICAL_AND then truthy?(left) ? right : false
      when :LOGICAL_OR then truthy?(left) ? left : right
      when :EQUALS then left == right
      when :NOT_EQUALS then left != right
      when :LESS_THAN then left < right
      when :LESS_EQUAL then left <= right
      when :GREATER_THAN then left > right
      when :GREATER_EQUAL then left >= right
      else
        raise JsonnetParseError, "unsupported operator #{node[:op]}"
      end
    when :if
      cond = eval_node(node[:cond])
      if truthy?(cond)
        eval_node(node[:then_expr])
      else
        eval_node(node[:else_expr])
      end
    when :array
      node[:elements].map { |elem| eval_node(elem) }
    when :array_comprehension
      result = []
      eval_comprehension(node[:clauses], 0) do
        result << eval_node(node[:expr])
      end
      result
    when :call
      callee = eval_node(node[:callee])
      args = node[:args].map { |arg| eval_node(arg) }
      apply_function(callee, args)
    when :field
      obj = eval_node(node[:object])
      fetch_field(obj, node[:name])
    when :index
      obj = eval_node(node[:object])
      index = eval_node(node[:index])
      fetch_index(obj, index)
    when :object
      build_object(node[:fields])
    when :object_comprehension
      obj = ObjectValue.new({}, Set.new, Set.new)
      with_self(obj) do
        eval_comprehension(node[:clauses], 0) do
          key = eval_object_key(node[:key])
          add_object_field(obj, key, eval_node(node[:value]), node[:op])
        end
      end
      obj
    else
      raise JsonnetParseError, "unsupported node #{node[:type]}"
    end
  end

  def eval_comprehension(clauses, idx, &block)
    return block.call if idx >= clauses.size

    clause = clauses[idx]
    case clause[:type]
    when :for
      iterable = eval_node(clause[:expr])
      values = case iterable
               when Array
                 iterable
               when Hash
                 iterable.keys
               when String
                 iterable.each_char.to_a
               else
                 raise JsonnetParseError, "comprehension expects array, object, or string"
               end
      values.each do |value|
        env_push
        env_set(clause[:name], value)
        eval_comprehension(clauses, idx + 1, &block)
        env_pop
      end
    when :if
      eval_comprehension(clauses, idx + 1, &block) if truthy?(eval_node(clause[:expr]))
    else
      raise JsonnetParseError, "unsupported comprehension clause #{clause[:type]}"
    end
  end

  def env_get(name)
    @env_stack.reverse_each do |scope|
      next unless scope.key?(name)

      value = scope[name]
      return value unless value.is_a?(LocalBinding)
      return value.value if value.value
      raise JsonnetParseError, "cyclic local #{name.inspect}" if value.evaluating

      value.evaluating = true
      value.value = eval_node(value.node)
      value.evaluating = false
      return value.value
    end

    raise JsonnetParseError, "undefined identifier #{name.inspect}"
  end

  def env_set(name, value)
    @env_stack.last[name] = value
  end

  def env_set_node(name, node)
    @env_stack.last[name] = LocalBinding.new(node, nil, false)
  end

  def env_push
    @env_stack << {}
  end

  def env_pop
    @env_stack.pop
  end

  def capture_env
    @env_stack.map(&:dup)
  end

  def with_env(env)
    prev = @env_stack
    @env_stack = env
    yield
  ensure
    @env_stack = prev
  end

  def apply_function(func, args)
    unless func.is_a?(FunctionValue)
      raise JsonnetParseError, "attempted to call a non-function"
    end

    params = func.params
    defaults = func.defaults
    raise JsonnetParseError, "too many arguments" if args.size > params.size

    with_env(func.env.map(&:dup)) do
      env_push
      params.each_with_index do |name, idx|
        if idx < args.size
          env_set(name, args[idx])
        elsif defaults.key?(name)
          env_set(name, eval_node(defaults[name]))
        else
          raise JsonnetParseError, "missing argument #{name.inspect}"
        end
      end
      value = eval_node(func.body)
      env_pop
      value
    end
  end

  def eval_object_key(node)
    value = eval_node(node)
    return value if value.is_a?(String)

    value.to_s
  end

  def build_object(fields)
    obj = ObjectValue.new({}, Set.new, Set.new)
    with_self(obj) do
      fields.each do |key_node, value_node, op|
        key = eval_object_key(key_node)
        add_object_field(obj, key, eval_node(value_node), op)
      end
    end
    obj
  end

  def add_object_field(obj, key, value, op)
    obj.fields[key] = value
    if field_hidden?(op)
      obj.hidden.add(key)
    else
      obj.hidden.delete(key)
    end
    if field_additive?(op)
      obj.merge_ops.add(key)
    else
      obj.merge_ops.delete(key)
    end
  end

  def current_self
    value = @self_stack.last
    raise JsonnetParseError, "self is not available here" unless value

    value
  end

  def current_super
    value = @super_stack.last
    raise JsonnetParseError, "super is not available here" unless value

    value
  end

  def with_self(value)
    @self_stack << value
    yield
  ensure
    @self_stack.pop
  end

  def with_super(value)
    @super_stack << value
    yield
  ensure
    @super_stack.pop
  end

  def field_hidden?(op)
    op == :double_colon || op == :plus_double_colon
  end

  def field_additive?(op)
    op == :plus_colon || op == :plus_double_colon
  end

  def apply_plus(left, right)
    if object_value?(left) && object_value?(right)
      merge_objects(left, right)
    else
      left + right
    end
  end

  def object_value?(value)
    value.is_a?(ObjectValue) || value.is_a?(Hash)
  end

  def coerce_object(value)
    return value if value.is_a?(ObjectValue)
    return ObjectValue.new(value.dup, Set.new, Set.new) if value.is_a?(Hash)

    nil
  end

  def merge_objects(left, right)
    left_obj = coerce_object(left)
    right_obj = coerce_object(right)
    raise JsonnetParseError, "object merge expects objects" unless left_obj && right_obj

    fields = left_obj.fields.dup
    hidden = left_obj.hidden.dup
    merge_ops = left_obj.merge_ops.dup

    right_obj.fields.each do |key, value|
      fields[key] = if right_obj.merge_ops.include?(key) && fields.key?(key)
                      add_values(fields[key], value)
                    else
                      value
                    end

      if right_obj.hidden.include?(key)
        hidden.add(key)
      else
        hidden.delete(key)
      end

      if right_obj.merge_ops.include?(key)
        merge_ops.add(key)
      else
        merge_ops.delete(key)
      end
    end

    ObjectValue.new(fields, hidden, merge_ops)
  end

  def add_values(left, right)
    if object_value?(left) && object_value?(right)
      merge_objects(left, right)
    else
      left + right
    end
  end

  def materialize(value, seen: Set.new)
    case value
    when ObjectValue
      object_id = value.__id__
      raise JsonnetParseError, "cyclic object detected" if seen.include?(object_id)

      seen.add(object_id)
      result = {}
      value.fields.each do |key, field_value|
        next if value.hidden.include?(key)

        result[key] = materialize(field_value, seen: seen)
      end
      seen.delete(object_id)
      result
    when Array
      object_id = value.__id__
      raise JsonnetParseError, "cyclic array detected" if seen.include?(object_id)

      seen.add(object_id)
      result = value.map { |item| materialize(item, seen: seen) }
      seen.delete(object_id)
      result
    when Hash
      object_id = value.__id__
      raise JsonnetParseError, "cyclic object detected" if seen.include?(object_id)

      seen.add(object_id)
      result = {}
      value.each do |key, field_value|
        result[key] = materialize(field_value, seen: seen)
      end
      seen.delete(object_id)
      result
    else
      value
    end
  end

  def fetch_field(obj, name)
    case obj
    when ObjectValue
      return obj.fields[name] if obj.fields.key?(name)
    when Hash
      return obj[name] if obj.key?(name)
      return obj[name.to_s] if obj.key?(name.to_s)
    end

    raise JsonnetParseError, "undefined field #{name.inspect}"
  end

  def fetch_index(obj, index)
    case obj
    when Array
      unless index.is_a?(Integer)
        raise JsonnetParseError, "array index must be integer"
      end

      obj[index]
    when String
      unless index.is_a?(Integer)
        raise JsonnetParseError, "string index must be integer"
      end

      obj[index]
    when Hash
      key = index.is_a?(String) ? index : index.to_s
      obj[key]
    when ObjectValue
      key = index.is_a?(String) ? index : index.to_s
      obj.fields[key]
    else
      raise JsonnetParseError, "unsupported index on #{obj.class}"
    end
  end

  def eval_import_path(expr)
    value = eval_node(expr)
    return value if value.is_a?(String)

    raise JsonnetParseError, "import expects a string path"
  end

  def evaluate_import(path)
    base = @base_dir || Dir.pwd
    full_path = File.expand_path(path, base)
    raise JsonnetParseError, "import not found: #{path}" unless File.exist?(full_path)

    content = File.read(full_path)
    parser = self.class.new(@lexer)
    parser.evaluate(content, filename: full_path)
  end

  def node(type, **data)
    { type: type, **data }
  end

  def truthy?(value)
    !(value.nil? || value == false)
  end

  # --- Token helpers -------------------------------------------------------

  def current
    @tokens[@index]
  end

  def advance
    tok = current
    @index += 1
    tok
  end

  def match?(*names)
    names.include?(current&.name)
  end

  def expect(name)
    tok = current
    raise JsonnetParseError, "expected #{name}, got #{tok&.name}" unless tok&.name == name

    advance
    tok
  end
end

if __FILE__ == $PROGRAM_NAME
  input = if ARGV[0]
            File.read(ARGV[0])
          else
            $stdin.read
          end
  parser = JsonnetParser.new
  result = parser.evaluate(input, filename: ARGV[0])
  puts JSON.pretty_generate(result)
end
