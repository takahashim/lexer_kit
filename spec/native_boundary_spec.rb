# frozen_string_literal: true

require "spec_helper"

# The boundary of the native extension (ext/lexer_kit_rust, on Nupur).
RSpec.describe "Native extension boundary" do
  before { skip "Native extension not available" unless LexerKit.native? }

  let(:program) do
    LexerKit.build do
      token :WORD, /[a-z]+/
      token :NUM, /[0-9]+/
      token :SPACE, " ", skip: true
    end.compile
  end

  # 64 KiB and more is lexed with the GVL released (GVL_RELEASE_MIN_BYTES).
  describe "an input long enough to release the GVL" do
    let(:input) { "abc 123 " * 20_000 } # 160,000 bytes, 40,000 tokens

    it "gives the same tokens through lowlevel_each and a stream" do
      expected = Array.new(20_000) { |i| [[:WORD, i * 8, 3], [:NUM, (i * 8) + 4, 3]] }.flatten(1)

      each = []
      program.lowlevel_each(input) { |id, start, len| each << [program.token_name(id), start, len] }
      expect(each).to eq(expected)

      stream = program.stream(input)
      streamed = []
      until stream.eof?
        streamed << [stream.token_name, stream.start, stream.len]
        stream.advance
      end
      expect(streamed).to eq(expected)
    end

    it "lets other threads lex at the same time" do
      results = Array.new(4) { Thread.new { program.tokenize(input).size } }.map(&:value)
      expect(results).to all(eq(40_000))
    end

    it "does not lock the caller's String" do
      text = +input
      count = 0
      program.each_rust_native(text) { count += 1 }
      expect(count).to eq(40_000)
      expect { text << "x" }.not_to raise_error
    end

    it "gives tokenize the same tokens as lowlevel_each" do
      expected = program.lowlevel_each(input).map { |id, start, len| [id, start, len] }
      expect(program.tokenize(input).map { |t| [t.id, t.start, t.len] }).to eq(expected)
    end

    it "gives lowlevel_all the same tokens as lowlevel_each, as one flat Array" do
      expected = program.lowlevel_each(input).to_a.flatten
      expect(program.lowlevel_all(input)).to eq(expected)
    end
  end

  describe "lowlevel_all" do
    it "reads the input as bytes, whatever its encoding" do
      flat = program.lowlevel_all("あ ab")
      expect(flat.each_slice(3).map { |id, start, len| [program.token_name(id), start, len] })
        .to eq([[:INVALID, 0, 1], [:INVALID, 1, 1], [:INVALID, 2, 1], [:WORD, 4, 2]])
      expect(program.lowlevel_all("ab".encode("UTF-16LE")).size % 3).to eq(0)
      expect(program.lowlevel_all("")).to eq([])
    end

    it "raises TypeError for an input that is not a String" do
      expect { program.lowlevel_all(:ab) }.to raise_error(TypeError, /expected String/)
    end
  end

  describe "lowlevel_each's block, run by the extension" do
    it "receives three arguments, so a lambda works" do
      seen = []
      program.lowlevel_each("ab 12", &->(id, start, len) { seen << [program.token_name(id), start, len] })
      expect(seen).to eq([[:WORD, 0, 2], [:NUM, 3, 2]])
    end

    it "passes break, throw and exceptions out as they left" do
      expect(program.lowlevel_each("ab 12 cd") { |_, start, _| break start if start == 3 }).to eq(3)
      expect(catch(:out) { program.lowlevel_each("ab 12") { throw :out, :thrown } }).to eq(:thrown)
      expect { program.lowlevel_each("ab") { raise IOError, "from the block" } }.to raise_error(IOError, "from the block")
    end

    it "may lex again and reload a program inside the block" do
      inner = []
      other = LexerKit::IR::Serializer.from_binary(program.to_binary) # not frozen, so it can be reloaded
      program.lowlevel_each("ab 12") do |_, start, _|
        other.load_rust_native(program.to_binary)
        program.lowlevel_each("cd") { |id, *| inner << [start, program.token_name(id)] }
        other.lowlevel_each("cd") { |id, *| inner << [start, other.token_name(id)] }
      end
      expect(inner).to eq([[0, :WORD], [0, :WORD], [3, :WORD], [3, :WORD]])
    end

    it "returns an Enumerator without a block" do
      expect(program.lowlevel_each("ab 12").to_a).to eq([[program.token_id(:WORD), 0, 2], [program.token_id(:NUM), 3, 2]])
      expect(program.lowlevel_each("").to_a).to eq([])
    end
  end

  describe LexerKit::LexStream do
    let(:stream) { program.stream("ab 12 cd").stream }

    it "is made only by CompiledProgram#stream" do
      expect { described_class.new }.to raise_error(TypeError, /allocator undefined/)
      expect(described_class).not_to respond_to(:create)
    end

    it "keeps its own copy of an unfrozen input" do
      input = +"ab 12"
      runner = program.stream(input)
      input.replace("XY")
      expect(runner.stream.input).to eq("ab 12")
      expect(runner.text).to eq("ab")
    end

    it "keeps a frozen input as it is" do
      input = "ab 12"
      expect(program.stream(input).stream.input).to equal(input)
    end

    it "peeks one token ahead by default" do
      expect(stream.peek_token_id).to eq(stream.peek_token_id(1))
      expect(program.token_name(stream.peek_token_id)).to eq(:NUM)
      expect([stream.peek_start, stream.peek_len]).to eq([3, 2])
    end

    it "answers nil past the end" do
      expect(stream.peek_token_id(3)).to be_nil
      3.times { stream.advance }
      expect([stream.eof?, stream.token_id, stream.start, stream.len]).to eq([true, nil, nil, nil])
    end

    it "rejects a negative lookahead and a wrong number of arguments" do
      expect { stream.peek_token_id(-1) }.to raise_error(ArgumentError, /non-negative/)
      expect { stream.peek_start(1, 2) }.to raise_error(ArgumentError)
      expect { stream.peek_len("1") }.to raise_error(TypeError)
    end
  end

  describe "the program handle" do
    it "is loaded before compile and from_binary return the program frozen" do
      expect(program).to be_frozen
      expect(program.rust_native_loaded?).to be(true)
      loaded = LexerKit::IR::CompiledProgram.from_binary(program.to_binary)
      expect([loaded.frozen?, loaded.rust_native_loaded?]).to eq([true, true])
    end

    it "lexes from several threads at once" do
      results = Array.new(8) { |i| Thread.new { program.tokenize("ab #{i}" * 100).size } }.map(&:value)
      expect(results).to all(eq(200))
    end

    it "is loaded on first use" do
      fresh = LexerKit::IR::Serializer.from_binary(program.to_binary)
      expect(fresh.rust_native_loaded?).to be(false)
      fresh.tokenize("ab")
      expect(fresh.rust_native_loaded?).to be(true)
    end

    it "takes only a String" do
      expect { program.create_rust_stream(:abc) }.to raise_error(TypeError)
      expect { program.lex_rust_native(nil) }.to raise_error(TypeError)
    end
  end

  describe "the input of tokenize, lowlevel_each and stream" do
    let(:string_like) { Struct.new(:to_str).new("ab") }

    [123, nil, :ab].each do |input|
      it "is refused with TypeError when it is #{input.inspect}" do
        expect { program.tokenize(input) }.to raise_error(TypeError, /expected String/)
        expect { program.lowlevel_each(input) { nil } }.to raise_error(TypeError, /expected String/)
        expect { program.lowlevel_each(input) }.to raise_error(TypeError, /expected String/)
        expect { program.stream(input) }.to raise_error(TypeError, /expected String/)
      end
    end

    it "is refused with TypeError when it merely responds to to_str" do
      expect { program.tokenize(string_like) }.to raise_error(TypeError)
      expect { program.lowlevel_each(string_like) { nil } }.to raise_error(TypeError)
      expect { program.stream(string_like) }.to raise_error(TypeError)
    end
  end

  it "defines InternalError outside StandardError, for a panic in the extension" do
    expect(LexerKit::InternalError.superclass).to eq(Exception)
  end
end
