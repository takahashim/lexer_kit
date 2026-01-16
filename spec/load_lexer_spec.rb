# frozen_string_literal: true

require_relative "../lib/lexer_kit"
require "tempfile"
require "tmpdir"
require "fileutils"

RSpec.describe "LexerKit.load_lexer" do
  let(:simple_builder) do
    LexerKit.build do
      token :PLUS, "+"
      token :MINUS, "-"
      token :NUMBER, /[0-9]+/
      token :WS, /[ \t]+/, skip: true
      error :INVALID
    end
  end

  describe "loading from same directory" do
    it "loads .lkt1 from caller's directory" do
      Dir.mktmpdir do |dir|
        # Create .lkt1 file
        lkt_path = File.join(dir, "test.lkt1")
        LexerKit::Generator.new(simple_builder.compile).write_lkt(lkt_path)

        # Create a loader script in the same directory
        loader_path = File.join(dir, "loader.rb")
        File.write(loader_path, <<~RUBY)
          require "lexer_kit"
          LexerKit.load_lexer("test.lkt1")
        RUBY

        # Execute and verify
        lexer = eval(File.read(loader_path), TOPLEVEL_BINDING, loader_path) # rubocop:disable Security/Eval
        expect(lexer).to be_a(LexerKit::IR::CompiledProgram)
        expect(lexer.tokens).to include(:PLUS, :MINUS, :NUMBER)
      end
    end
  end

  describe "loading with dir: parameter" do
    it "loads from relative directory" do
      Dir.mktmpdir do |dir|
        # Create subdirectory with .lkt1
        lexers_dir = File.join(dir, "lexers")
        FileUtils.mkdir_p(lexers_dir)
        lkt_path = File.join(lexers_dir, "my_lexer.lkt1")
        LexerKit::Generator.new(simple_builder.compile).write_lkt(lkt_path)

        # Create loader in parent directory
        loader_path = File.join(dir, "loader.rb")
        File.write(loader_path, <<~RUBY)
          require "lexer_kit"
          LexerKit.load_lexer("my_lexer.lkt1", dir: "lexers")
        RUBY

        lexer = eval(File.read(loader_path), TOPLEVEL_BINDING, loader_path) # rubocop:disable Security/Eval
        expect(lexer).to be_a(LexerKit::IR::CompiledProgram)
        expect(lexer.tokens).to include(:PLUS, :MINUS, :NUMBER)
      end
    end

    it "loads from parent directory with .." do
      Dir.mktmpdir do |dir|
        # Create .lkt1 in data/lexers
        data_dir = File.join(dir, "data", "lexers")
        FileUtils.mkdir_p(data_dir)
        lkt_path = File.join(data_dir, "shared.lkt1")
        LexerKit::Generator.new(simple_builder.compile).write_lkt(lkt_path)

        # Create loader in lib/my_gem
        lib_dir = File.join(dir, "lib", "my_gem")
        FileUtils.mkdir_p(lib_dir)
        loader_path = File.join(lib_dir, "parser.rb")
        File.write(loader_path, <<~RUBY)
          require "lexer_kit"
          LexerKit.load_lexer("shared.lkt1", dir: "../../data/lexers")
        RUBY

        lexer = eval(File.read(loader_path), TOPLEVEL_BINDING, loader_path) # rubocop:disable Security/Eval
        expect(lexer).to be_a(LexerKit::IR::CompiledProgram)
        expect(lexer.tokens).to include(:PLUS, :MINUS, :NUMBER)
      end
    end

    it "rejects absolute paths" do
      Dir.mktmpdir do |dir|
        loader_path = File.join(dir, "loader.rb")
        File.write(loader_path, <<~RUBY)
          require "lexer_kit"
          LexerKit.load_lexer("test.lkt1", dir: "/absolute/path")
        RUBY

        expect { eval(File.read(loader_path), TOPLEVEL_BINDING, loader_path) }.to raise_error(ArgumentError, /Absolute path not allowed/) # rubocop:disable Security/Eval
      end
    end
  end

  describe "error handling" do
    it "raises error when file not found" do
      Dir.mktmpdir do |dir|
        loader_path = File.join(dir, "loader.rb")
        File.write(loader_path, <<~RUBY)
          require "lexer_kit"
          LexerKit.load_lexer("nonexistent.lkt1")
        RUBY

        expect { eval(File.read(loader_path), TOPLEVEL_BINDING, loader_path) }.to raise_error(ArgumentError, /Lexer not found/) # rubocop:disable Security/Eval
      end
    end

    it "raises error when called from eval without dir:" do
      expect { eval('LexerKit.load_lexer("test.lkt1")') }.to raise_error(ArgumentError, /Cannot auto-detect directory from eval context/) # rubocop:disable Style/EvalWithLocation
    end

    it "works from eval when dir: is provided" do
      Dir.mktmpdir do |dir|
        lkt_path = File.join(dir, "test.lkt1")
        LexerKit::Generator.new(simple_builder.compile).write_lkt(lkt_path)

        # Change to the temp directory so relative path works
        Dir.chdir(dir) do
          lexer = eval('LexerKit.load_lexer("test.lkt1", dir: ".")') # rubocop:disable Style/EvalWithLocation
          expect(lexer).to be_a(LexerKit::IR::CompiledProgram)
        end
      end
    end
  end
end
