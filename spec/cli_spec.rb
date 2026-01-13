# frozen_string_literal: true

require_relative "../lib/lexer_kit"
require_relative "../lib/lexer_kit/cli"
require "tempfile"
require "tmpdir"
require "json"

RSpec.describe LexerKit::CLI do
  let(:simple_dsl_path) { File.expand_path("fixtures/simple_lexer.rb", __dir__) }
  let(:json_dsl_path) { File.expand_path("fixtures/json_lexer.rb", __dir__) }

  # Helper to create a temporary .lkt1 file from DSL
  def with_lkt1_file(dsl_path)
    compiled = LexerKit::CLI.load_builder(dsl_path).compile
    Tempfile.create(["lexer", ".lkt1"]) do |f|
      generator = LexerKit::Generator.new(compiled)
      generator.write_lkt(f.path)
      yield f.path
    end
  end

  describe ".run" do
    it "shows help with --help" do
      expect { LexerKit::CLI.run(["--help"]) }.to output(/Usage:/).to_stdout
    end

    it "shows help with -h" do
      expect { LexerKit::CLI.run(["-h"]) }.to output(/Usage:/).to_stdout
    end

    it "shows version with --version" do
      expect { LexerKit::CLI.run(["--version"]) }.to output(/lexer_kit/).to_stdout
    end

    it "shows version with -v" do
      expect { LexerKit::CLI.run(["-v"]) }.to output(/lexer_kit/).to_stdout
    end

    it "returns error for unknown command" do
      expect { LexerKit::CLI.run(["unknown"]) }.to output(/Unknown command/).to_stderr
    end
  end

  describe ".load_lexer" do
    it "loads .lkt1 file" do
      # Compile first, then load
      compiled = LexerKit::CLI.load_builder(simple_dsl_path).compile
      Tempfile.create(["test", ".lkt1"]) do |f|
        generator = LexerKit::Generator.new(compiled)
        generator.write_lkt(f.path)

        lexer = LexerKit::CLI.load_lexer(f.path)
        expect(lexer).to be_a(LexerKit::IR::CompiledProgram)
        expect(lexer.tokens).to include(:PLUS, :MINUS, :NUMBER)
      end
    end

    it "raises for non-.lkt1 extension" do
      Tempfile.create(["test", ".rb"]) do |f|
        f.write("test")
        f.flush
        expect { LexerKit::CLI.load_lexer(f.path) }.to raise_error(ArgumentError, /Expected .lkt1 or .lkb1 file/)
      end
    end

    it "raises for non-existent file" do
      expect { LexerKit::CLI.load_lexer("nonexistent.rb") }.to raise_error(ArgumentError, /File not found/)
    end
  end

  describe ".load_builder" do
    it "loads builder from DSL file" do
      builder = LexerKit::CLI.load_builder(simple_dsl_path)
      expect(builder).to be_a(LexerKit::Builder)
    end
  end

  describe "compile command" do
    it "compiles to .lkt1 binary" do
      Tempfile.create(["output", ".lkt1"]) do |f|
        result = LexerKit::CLI.run(["compile", simple_dsl_path, "-o", f.path])
        expect(result).to eq(0)

        # Verify it's a valid .lkt1 file by loading it
        loaded = LexerKit::Core.load_lkt(f.path)
        expect(loaded).to be_a(LexerKit::IR::CompiledProgram)
        expect(loaded.tokens).to include(:PLUS, :MINUS, :NUMBER)
      end
    end

    it "uses default output path (.lkt1)" do
      Dir.mktmpdir do |dir|
        input_path = File.join(dir, "test_lexer.rb")
        File.write(input_path, File.read(simple_dsl_path))

        result = LexerKit::CLI.run(["compile", input_path])
        expect(result).to eq(0)

        output_path = File.join(dir, "test_lexer.lkt1")
        expect(File.exist?(output_path)).to be true
      end
    end

    it "returns error for missing file" do
      expect { LexerKit::CLI.run(["compile", "nonexistent.rb"]) }.to output(/File not found/).to_stderr
    end

    it "returns error for no input" do
      expect { LexerKit::CLI.run(["compile"]) }.to output(/No input file/).to_stderr
    end
  end

  describe "info command" do
    it "shows info for .lkt1 file" do
      with_lkt1_file(simple_dsl_path) do |lkt1_path|
        expect { LexerKit::CLI.run(["info", lkt1_path]) }
          .to output(/LexerKit Compiled Program/).to_stdout
      end
    end

    it "shows token list" do
      with_lkt1_file(simple_dsl_path) do |lkt1_path|
        expect { LexerKit::CLI.run(["info", lkt1_path]) }
          .to output(/PLUS/).to_stdout
      end
    end

    it "shows mode information" do
      with_lkt1_file(simple_dsl_path) do |lkt1_path|
        expect { LexerKit::CLI.run(["info", lkt1_path]) }
          .to output(/Modes/).to_stdout
      end
    end
  end

  describe "lex command" do
    it "tokenizes input from file" do
      with_lkt1_file(simple_dsl_path) do |lkt1_path|
        Tempfile.create(["input", ".txt"]) do |f|
          f.write("1 + 2 - 3")
          f.flush

          expect { LexerKit::CLI.run(["lex", lkt1_path, f.path]) }
            .to output(/NUMBER.*PLUS.*NUMBER.*MINUS.*NUMBER/m).to_stdout
        end
      end
    end

    it "outputs json format" do
      with_lkt1_file(simple_dsl_path) do |lkt1_path|
        Tempfile.create(["input", ".txt"]) do |f|
          f.write("1 + 2")
          f.flush

          output = capture_stdout { LexerKit::CLI.run(["lex", "-f", "json", lkt1_path, f.path]) }
          parsed = JSON.parse(output)
          expect(parsed).to be_an(Array)
          expect(parsed.map { |t| t["token"] }).to include("NUMBER", "PLUS")
        end
      end
    end

    it "outputs simple format" do
      with_lkt1_file(simple_dsl_path) do |lkt1_path|
        Tempfile.create(["input", ".txt"]) do |f|
          f.write("1")
          f.flush

          expect { LexerKit::CLI.run(["lex", "-f", "simple", lkt1_path, f.path]) }
            .to output(/NUMBER/).to_stdout
        end
      end
    end
  end

  describe "compile --dry-run" do
    it "detects no conflicts in simple lexer" do
      expect { LexerKit::CLI.run(["compile", "--dry-run", simple_dsl_path]) }
        .to output(/No conflicts found/).to_stderr
    end

    it "does not create output file" do
      Dir.mktmpdir do |dir|
        input_path = File.join(dir, "test_lexer.rb")
        File.write(input_path, File.read(simple_dsl_path))

        LexerKit::CLI.run(["compile", "--dry-run", input_path])

        output_path = File.join(dir, "test_lexer.lkt1")
        expect(File.exist?(output_path)).to be false
      end
    end
  end

  describe "diagnostic error rendering" do
    it "renders diagnostic error with source context for missing delimiter" do
      Dir.mktmpdir do |dir|
        bad_dsl = File.join(dir, "bad_lexer.rb")
        File.write(bad_dsl, <<~RUBY)
          LexerKit.build do
            delimited :TEXT
          end
        RUBY

        expect { LexerKit::CLI.run(["compile", bad_dsl]) }
          .to output(/delimited requires.*delimiter/).to_stderr
      end
    end

    it "includes source line in diagnostic output" do
      Dir.mktmpdir do |dir|
        bad_dsl = File.join(dir, "bad_lexer.rb")
        File.write(bad_dsl, <<~RUBY)
          LexerKit.build do
            delimited :TEXT
          end
        RUBY

        expect { LexerKit::CLI.run(["compile", bad_dsl]) }
          .to output(/delimited :TEXT/).to_stderr
      end
    end

    it "includes caret marker in diagnostic output" do
      Dir.mktmpdir do |dir|
        bad_dsl = File.join(dir, "bad_lexer.rb")
        File.write(bad_dsl, <<~RUBY)
          LexerKit.build do
            delimited :TEXT
          end
        RUBY

        expect { LexerKit::CLI.run(["compile", bad_dsl]) }
          .to output(/\^/).to_stderr
      end
    end

    it "renders scan_until error with source context" do
      Dir.mktmpdir do |dir|
        bad_dsl = File.join(dir, "bad_lexer.rb")
        File.write(bad_dsl, <<~RUBY)
          LexerKit.build do
            scan_until :COMMENT, open: "/*"
          end
        RUBY

        expect { LexerKit::CLI.run(["compile", bad_dsl]) }
          .to output(/scan_until requires.*close/).to_stderr
      end
    end

    it "renders text_block error with source context" do
      Dir.mktmpdir do |dir|
        bad_dsl = File.join(dir, "bad_lexer.rb")
        File.write(bad_dsl, <<~RUBY)
          LexerKit.build do
            text_block :STR, open: "|||"
          end
        RUBY

        expect { LexerKit::CLI.run(["compile", bad_dsl]) }
          .to output(/text_block requires.*close/).to_stderr
      end
    end

    it "renders scan_until error for missing open parameter" do
      Dir.mktmpdir do |dir|
        bad_dsl = File.join(dir, "bad_lexer.rb")
        File.write(bad_dsl, <<~RUBY)
          LexerKit.build do
            scan_until :COMMENT, close: "*/"
          end
        RUBY

        expect { LexerKit::CLI.run(["compile", bad_dsl]) }
          .to output(/scan_until requires.*open/).to_stderr
      end
    end

    it "renders text_block error for invalid indent option" do
      Dir.mktmpdir do |dir|
        bad_dsl = File.join(dir, "bad_lexer.rb")
        File.write(bad_dsl, <<~RUBY)
          LexerKit.build do
            text_block :STR, open: "|||", close: "|||", indent: :invalid
          end
        RUBY

        expect { LexerKit::CLI.run(["compile", bad_dsl]) }
          .to output(/text_block indent must be :same_or_less or :none/).to_stderr
      end
    end
  end

  private

  def capture_stdout
    original = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = original
  end
end
