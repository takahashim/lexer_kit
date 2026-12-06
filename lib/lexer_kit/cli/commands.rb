# frozen_string_literal: true

module LexerKit
  module CLI
    module Commands
      # Compile DSL to .lkt1 or .lkb1 binary format
      module Compile
        def self.run(argv)
          options = { output: nil, verbose: false, dry_run: false }

          parser = OptionParser.new do |opts|
            opts.banner = "Usage: lexer_kit compile [options] <file.rb>"

            opts.on("-o", "--output FILE", "Output file (default: <input>.lkt1)") do |v|
              options[:output] = v
            end

            opts.on("--verbose", "Show conflict warnings") do
              options[:verbose] = true
            end

            opts.on("-n", "--dry-run", "Check for conflicts without generating output") do
              options[:dry_run] = true
            end

            opts.on("-h", "--help", "Show this help") do
              puts opts
              return 0
            end
          end

          parser.parse!(argv)

          if argv.empty?
            warn "error: No input file specified"
            warn parser.banner
            return 1
          end

          path = argv.shift
          unless File.exist?(path)
            warn "error: File not found: #{path}"
            return 1
          end

          # Load builder
          builder = LexerKit.load_builder(path)

          # Check for conflicts with --verbose or --dry-run
          if options[:verbose] || options[:dry_run]
            conflicts = builder.check_conflicts
            if conflicts.any?
              conflicts.each do |c|
                warn "warning: #{c.token1} vs #{c.token2}: #{c.description}"
              end
              warn ""
              warn "#{conflicts.size} potential conflict(s) found"
            elsif options[:dry_run]
              warn "No conflicts found."
            end
          end

          # Exit early if dry-run
          if options[:dry_run]
            return 0
          end

          # Compile
          compiled = builder.compile

          # Write output
          output_path = options[:output] || default_output_path(path)
          if File.expand_path(output_path) == File.expand_path(path)
            warn "error: Output file is the input file: #{output_path}"
            return 1
          end
          if output_path.end_with?(".lkb1")
            Format::LKB1.save(compiled, path: output_path)
          else
            Format::LKT1.save(compiled, path: output_path)
          end
          warn "Compiled: #{output_path}"

          0
        end

        # file.rb => file.lkt1; any other name gets .lkt1 appended
        def self.default_output_path(path)
          path.end_with?(".rb") ? "#{path.delete_suffix('.rb')}.lkt1" : "#{path}.lkt1"
        end
      end

      # Show lexer information
      module Info
        def self.run(argv)
          parser = OptionParser.new do |opts|
            opts.banner = "Usage: lexer_kit info <file>"

            opts.on("-h", "--help", "Show this help") do
              puts opts
              return 0
            end
          end

          parser.parse!(argv)

          if argv.empty?
            warn "error: No input file specified"
            warn parser.banner
            return 1
          end

          path = argv.shift
          lexer = CLI.load_lexer(path)

          puts "LexerKit Compiled Program"
          puts "  Version:      #{lexer.version}"
          puts "  Native:       #{LexerKit.native? ? 'enabled' : 'disabled'}"
          puts

          puts "Tokens (#{lexer.tokens.size}):"
          lexer.tokens.each do |name|
            puts "  #{lexer.token_id(name).to_s.rjust(3)}: #{name}"
          end
          puts

          puts "Modes (#{lexer.modes.size}):"
          lexer.modes.each do |name|
            offset = lexer.mode_offset(name)
            puts "  - #{name} (offset: #{offset})"
          end
          puts

          puts "Statistics:"
          puts "  Instructions: #{lexer.instructions.size}"
          puts "  DFA tables:   #{lexer.dfa_tables.size}"
          puts "  Jump tables:  #{lexer.jump_tables.size}"
          puts "  Keywords:     #{lexer.keyword_tables.size}"
          puts "  Constants:    #{lexer.constant_pool.size}"

          # Calculate binary size
          binary_size = lexer.to_binary.bytesize
          puts "  Binary size:  #{format_size(binary_size)}"

          0
        end

        def self.format_size(bytes)
          if bytes < 1024
            "#{bytes} bytes"
          elsif bytes < 1024 * 1024
            "#{(bytes / 1024.0).round(1)} KB"
          else
            "#{(bytes / 1024.0 / 1024.0).round(2)} MB"
          end
        end
      end

      # Tokenize input
      module Lex
        def self.run(argv)
          options = { format: "table", color: $stdout.tty? }

          parser = OptionParser.new do |opts|
            opts.banner = "Usage: lexer_kit lex <lexer> [input]"

            opts.on("-f", "--format FORMAT", %w[table json simple], "Output format (table, json, simple)") do |v|
              options[:format] = v
            end

            opts.on("--no-color", "Disable colored output") do
              options[:color] = false
            end

            opts.on("-h", "--help", "Show this help") do
              puts opts
              return 0
            end
          end

          parser.parse!(argv)

          if argv.empty?
            warn "error: No lexer file specified"
            warn parser.banner
            return 1
          end

          lexer_path = argv.shift
          lexer = CLI.load_lexer(lexer_path)

          # Read input as bytes: token offsets are byte offsets
          input = if argv.empty?
                    $stdin.binmode.read
                  else
                    File.binread(argv.shift)
                  end

          # Collect tokens
          tokens = []
          source = Core::Source.new(input)
          source.line_index!

          lexer.lowlevel_each(input) do |tok_id, start, len|
            line, col = source.line_col(start)
            tokens << {
              id: tok_id,
              name: lexer.token_name(tok_id),
              # A token may end inside a multibyte character, so its text is scrubbed for output
              text: input.byteslice(start, len).force_encoding(Encoding::UTF_8).scrub,
              line: line,
              col: col,
              start: start,
              len: len
            }
          end

          # Output
          case options[:format]
          when "json"
            output_json(tokens)
          when "simple"
            output_simple(tokens)
          else
            output_table(tokens, options[:color])
          end

          0
        end

        def self.output_json(tokens)
          result = tokens.map do |t|
            {
              token: t[:name].to_s,
              text: t[:text],
              line: t[:line],
              col: t[:col],
              start: t[:start],
              len: t[:len]
            }
          end
          puts JSON.pretty_generate(result)
        end

        def self.output_simple(tokens)
          tokens.each do |t|
            puts "#{t[:name]} #{t[:text].inspect}"
          end
        end

        def self.output_table(tokens, color)
          # Header
          puts "  LINE:COL  TOKEN            TEXT"
          puts "  --------  ---------------  --------------------"

          tokens.each do |t|
            pos = "#{t[:line]}:#{t[:col]}"
            name = t[:name].to_s
            text = truncate(t[:text].inspect, 40)

            if color
              puts "  #{pos.rjust(8)}  \e[36m#{name.ljust(15)}\e[0m  #{text}"
            else
              puts "  #{pos.rjust(8)}  #{name.ljust(15)}  #{text}"
            end
          end

          puts
          puts "#{tokens.size} tokens"
        end

        def self.truncate(str, max)
          if str.length > max
            "#{str[0, max - 3]}..."
          else
            str
          end
        end
      end

      # Disassemble a .lkt1 file
      module Disasm
        def self.run(argv)
          options = { dfa: nil, jump: nil, keyword: nil }

          parser = OptionParser.new do |opts|
            opts.banner = "Usage: lexer_kit disasm [options] <file.lkt1|file.lkb1>"

            opts.on("--dfa INDEX", Integer, "Show DFA table at INDEX") do |v|
              options[:dfa] = v
            end

            opts.on("--jump INDEX", Integer, "Show jump table at INDEX") do |v|
              options[:jump] = v
            end

            opts.on("--keyword INDEX", Integer, "Show keyword table at INDEX") do |v|
              options[:keyword] = v
            end

            opts.on("-h", "--help", "Show this help") do
              puts opts
              return 0
            end
          end

          parser.parse!(argv)

          if argv.empty?
            warn "error: No input file specified"
            warn parser.banner
            return 1
          end

          path = argv.shift
          program = CLI.load_lexer(path)

          require "lexer_kit/debug"

          if options[:dfa]
            dfa = program.dfa_tables[options[:dfa]]
            raise ArgumentError, "DFA table #{options[:dfa]} not found" unless dfa

            puts Debug::Visualizer.format_dfa(dfa, program: program)
          elsif options[:jump]
            table = program.jump_tables[options[:jump]]
            raise ArgumentError, "Jump table #{options[:jump]} not found" unless table

            puts Debug::Visualizer.format_jump_table(table)
          elsif options[:keyword]
            table = program.keyword_tables[options[:keyword]]
            raise ArgumentError, "Keyword table #{options[:keyword]} not found" unless table

            puts Debug::Visualizer.format_keyword_table(table, program: program)
          else
            puts Debug::Disassembler.new(program).disassemble
          end

          0
        end
      end

      # Visualize DFA as Graphviz DOT
      module Visualize
        def self.run(argv)
          options = { dfa: 0, output: nil }

          parser = OptionParser.new do |opts|
            opts.banner = "Usage: lexer_kit visualize [options] <file.lkt1|file.lkb1>"

            opts.on("--dfa INDEX", Integer, "DFA table index (default: 0)") do |v|
              options[:dfa] = v
            end

            opts.on("-o", "--output FILE", "Output file (default: stdout)") do |v|
              options[:output] = v
            end

            opts.on("-h", "--help", "Show this help") do
              puts opts
              puts
              puts "Examples:"
              puts "  lexer_kit visualize lexer.lkt1 | dot -Tpng -o dfa.png"
              puts "  lexer_kit visualize --dfa 1 lexer.lkt1 -o dfa.dot"
              return 0
            end
          end

          parser.parse!(argv)

          if argv.empty?
            warn "error: No input file specified"
            warn parser.banner
            return 1
          end

          path = argv.shift
          program = CLI.load_lexer(path)

          require "lexer_kit/debug"

          dfa = program.dfa_tables[options[:dfa]]
          raise ArgumentError, "DFA table #{options[:dfa]} not found" unless dfa

          dot = Debug::Visualizer.dfa_to_dot(dfa, program: program)

          if options[:output]
            File.write(options[:output], dot)
            warn "Written: #{options[:output]}"
          else
            puts dot
          end

          0
        end
      end
    end
  end
end
