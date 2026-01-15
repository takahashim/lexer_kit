# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe LexerKit::Trie do
  describe ".build" do
    it "builds trie with simple literals" do
      trie = described_class.build([
        ["if", 10],
        ["else", 11],
        ["elsif", 12]
      ])

      expect(trie).to be_a(String)
      expect(trie.encoding).to eq(Encoding::ASCII_8BIT)

      # Verify via VM.match_trie
      result = LexerKit::VM.match_trie(trie, "if x")
      expect(result).to eq(length: 2, order: 0, action_ip: 10)

      result = LexerKit::VM.match_trie(trie, "elsif y")
      expect(result).to eq(length: 5, order: 2, action_ip: 12)
    end

    it "handles longest match correctly" do
      trie = described_class.build([
        ["if", 10],
        ["ifdef", 20]
      ])

      result = LexerKit::VM.match_trie(trie, "ifdef x")
      expect(result[:length]).to eq(5)
      expect(result[:action_ip]).to eq(20)
    end

    it "respects order for overlapping matches" do
      trie = described_class.build([
        ["else", 10],
        ["elsif", 20]
      ])

      # "else" defined first (order=0), "elsif" second (order=1)
      # Both match "else", but "else" wins due to lower order
      result = LexerKit::VM.match_trie(trie, "else ")
      expect(result[:order]).to eq(0)
      expect(result[:action_ip]).to eq(10)
    end
  end

  describe "#initialize + #encode" do
    it "builds trie with explicit order and action_ref" do
      trie = described_class.new([
        ["if", 1, 100],
        ["else", 0, 200]  # lower order = higher priority
      ])

      binary = trie.encode

      result = LexerKit::VM.match_trie(binary, "else ")
      expect(result[:order]).to eq(0)
      expect(result[:action_ip]).to eq(200)
    end

    it "supports label-based action_ref" do
      trie = described_class.new([
        ["if", 0, :action_if],
        ["else", 1, :action_else]
      ])

      binary = trie.encode(labels: { action_if: 100, action_else: 200 })

      result = LexerKit::VM.match_trie(binary, "if ")
      expect(result[:action_ip]).to eq(100)

      result = LexerKit::VM.match_trie(binary, "else ")
      expect(result[:action_ip]).to eq(200)
    end

    it "raises error for unknown labels" do
      trie = described_class.new([["if", 0, :unknown_label]])

      expect {
        trie.encode(labels: {})
      }.to raise_error(ArgumentError, /Unknown label: unknown_label/)
    end
  end

  describe "edge cases" do
    it "handles empty trie" do
      trie = described_class.build([])
      expect(trie).to be_a(String)

      result = LexerKit::VM.match_trie(trie, "test")
      expect(result).to be_nil
    end

    it "handles UTF-8 literals" do
      trie = described_class.build([
        ["こんにちは", 10],
        ["世界", 20]
      ])

      result = LexerKit::VM.match_trie(trie, "こんにちは世界")
      expect(result[:length]).to eq("こんにちは".bytesize)
      expect(result[:action_ip]).to eq(10)
    end
  end

  describe "input validation" do
    describe "literal validation" do
      it "rejects empty string literals" do
        expect {
          described_class.new([["", 0, 10]])
        }.to raise_error(ArgumentError, /literal must be a non-empty string/)
      end

      it "rejects nil literals" do
        expect {
          described_class.new([[nil, 0, 10]])
        }.to raise_error(ArgumentError, /literal must be a non-empty string/)
      end
    end

    describe "order validation" do
      it "rejects order > 0xFFFE" do
        expect {
          described_class.new([["test", 0xFFFF, 10]])
        }.to raise_error(ArgumentError, /order must be in range 0\.\.0xFFFE/)
      end

      it "rejects negative order" do
        expect {
          described_class.new([["test", -1, 10]])
        }.to raise_error(ArgumentError, /order must be in range 0\.\.0xFFFE/)
      end

      it "accepts order = 0xFFFE" do
        trie = described_class.new([["test", 0xFFFE, 10]])
        expect(trie).to be_a(described_class)
      end
    end

    describe "action_ip validation" do
      it "rejects action_ip > 0xFFFFFFFF (32-bit overflow)" do
        expect {
          described_class.new([["test", 0, 0x100000000]]).encode
        }.to raise_error(ArgumentError, /action_ip must be in range 0\.\.0xFFFFFFFF/)
      end

      it "rejects negative action_ip" do
        expect {
          described_class.new([["test", 0, -1]]).encode
        }.to raise_error(ArgumentError, /action_ip must be in range 0\.\.0xFFFFFFFF/)
      end

      it "accepts action_ip = 0xFFFFFFFF (reserved value for non-terminal nodes)" do
        trie = described_class.new([["test", 0, 0xFFFFFFFF]])
        binary = trie.encode
        expect(binary).to be_a(String)
      end

      it "accepts action_ip = 0xFFFFFFFE (max normal value)" do
        trie = described_class.new([["test", 0, 0xFFFFFFFE]])
        binary = trie.encode
        expect(binary).to be_a(String)
      end
    end

    describe "labels validation" do
      it "rejects Integer keys in labels" do
        trie = described_class.new([["test", 0, :label1]])
        expect {
          trie.encode(labels: { 1 => 100, :label1 => 200 })
        }.to raise_error(ArgumentError, /labels must have Symbol keys only.*found Integer keys: \[1\]/)
      end

      it "accepts Symbol keys in labels" do
        trie = described_class.new([["test", 0, :label1]])
        binary = trie.encode(labels: { label1: 100 })
        expect(binary).to be_a(String)
      end
    end
  end
end
