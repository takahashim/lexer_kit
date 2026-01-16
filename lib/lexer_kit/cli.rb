# frozen_string_literal: true

require "optparse"
require "json"

module LexerKit
  # Command-line interface for LexerKit
  module CLI
    VERSION = LexerKit::VERSION

    class << self
      def run(argv)
        if argv.empty? || argv[0] == "-h" || argv[0] == "--help"
          print_help
          return 0
        end

        if ["-v", "--version"].include?(argv[0])
          puts "lexer_kit #{VERSION}"
          return 0
        end

        command = argv.shift
        case command
        when "compile"
          Commands::Compile.run(argv)
        when "lex"
          Commands::Lex.run(argv)
        when "info"
          Commands::Info.run(argv)
        when "disasm"
          Commands::Disasm.run(argv)
        when "visualize"
          Commands::Visualize.run(argv)
        else
          warn "Unknown command: #{command}"
          warn "Run 'lexer_kit --help' for usage."
          1
        end
      rescue StandardError => e
        render_error(e)
        1
      end

      def render_error(error, color: $stderr.tty?)
        if error.respond_to?(:render)
          warn error.render(color: color)
        else
          warn "error: #{error.message}"
        end
      end

      def print_help
        puts <<~HELP
          Usage: lexer_kit <command> [options] [arguments]

          Commands:
            compile   Compile DSL file to .lkt1 or .lkb1
            lex       Tokenize input with a lexer
            info      Show lexer information
            disasm    Disassemble a .lkt1 or .lkb1 file
            visualize Output DFA as Graphviz DOT format

          Options:
            -h, --help     Show this help
            -v, --version  Show version

          Examples:
            lexer_kit compile json_lexer.rb
            lexer_kit compile json_lexer.rb --verbose  # show conflict warnings
            lexer_kit compile json_lexer.rb --dry-run  # check conflicts only
            lexer_kit lex json_lexer.lkt1 data.json
            lexer_kit info json_lexer.lkt1
            lexer_kit lex json_lexer.lkb1 data.json
            lexer_kit info json_lexer.lkb1
            lexer_kit visualize json_lexer.lkt1 | dot -Tpng -o dfa.png
        HELP
      end
    end

    # Load lexer from .lkt1 or .lkb1 file
    def self.load_lexer(path)
      raise ArgumentError, "File not found: #{path}" unless File.exist?(path)

      if path.end_with?(".lkt1")
        Core.load_lkt(path)
      elsif path.end_with?(".lkb1")
        Core.load_lkb(path)
      else
        raise ArgumentError, "Expected .lkt1 or .lkb1 file: #{path}"
      end
    end

    # Load builder from DSL file
    def self.load_builder(path)
      content = File.read(path)
      result = eval(content, TOPLEVEL_BINDING, path) # rubocop:disable Security/Eval

      return result if result.is_a?(Builder)

      raise ArgumentError, "DSL file must return LexerKit::Builder instance"
    end
  end
end

require_relative "cli/commands"
