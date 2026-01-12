# frozen_string_literal: true

require_relative "../lib/lexer_kit"

RSpec.describe LexerKit::Builder::Validator do
  describe "#validate!" do
    it "raises error for undefined mode" do
      builder = LexerKit.build do
        token :OPEN, "{", push: :undefined_mode
        error :INVALID
      end

      expect do
        described_class.new(builder).validate!
      end.to raise_error(LexerKit::Core::DiagnosticError, /undefined mode :undefined_mode/)
    end

    it "suggests similar mode name" do
      builder = LexerKit.build do
        token :OPEN, "{", push: :strng
        mode :string do
          token :CLOSE, "}", pop: true
        end
        error :INVALID
      end

      expect do
        described_class.new(builder).validate!
      end.to raise_error(LexerKit::Core::DiagnosticError) do |error|
        expect(error.message).to include("undefined mode :strng")
        expect(error.diagnostic.notes).to include("did you mean :string?")
      end
    end

    it "allows forward reference to mode" do
      builder = LexerKit.build do
        token :OPEN, "{", push: :inner
        mode :inner do
          token :CLOSE, "}", pop: true
        end
        error :INVALID
      end

      expect do
        described_class.new(builder).validate!
      end.not_to raise_error
    end

    it "does not suggest when no similar mode exists" do
      builder = LexerKit.build do
        token :OPEN, "{", push: :xyz
        mode :string do
          token :CLOSE, "}", pop: true
        end
        error :INVALID
      end

      expect do
        described_class.new(builder).validate!
      end.to raise_error(LexerKit::Core::DiagnosticError) do |error|
        expect(error.message).to include("undefined mode :xyz")
        expect(error.message).not_to include("did you mean")
      end
    end

    it "allows push to default mode" do
      builder = LexerKit.build do
        mode :inner do
          token :CLOSE, "}", push: :default
        end
        token :OPEN, "{", push: :inner
        error :INVALID
      end

      expect do
        described_class.new(builder).validate!
      end.not_to raise_error
    end
  end
end
