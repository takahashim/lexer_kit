# LexerKit Benchmarks

## ファイル一覧

| ファイル | 目的 |
|---------|------|
| `throughput.rb` | 各言語レクサーのスループット計測 (MB/s, tokens/s) |
| `api_comparison.rb` | LexerKit API比較 (stream, tokenize, lowlevel_each) |
| `vs_strscan.rb` | LexerKit vs StringScanner の性能比較 |
| `profile.rb` | StackProf によるプロファイリング |

## 実行方法

```bash
cd /path/to/lexer_kit

# スループット計測
ruby benchmark/throughput.rb

# API比較
ruby benchmark/api_comparison.rb

# StringScanner比較 (benchmark-ips使用)
ruby benchmark/vs_strscan.rb

# プロファイリング
ruby benchmark/profile.rb
ruby benchmark/profile.rb --lexer=ecmascript --size=50000
ruby benchmark/profile.rb --flamegraph
```

## 依存関係

```ruby
# Gemfile
gem "benchmark-ips"
gem "stackprof"
```

## プロファイリングのフレームグラフ出力

```bash
ruby benchmark/profile.rb --flamegraph
stackprof --d3-flamegraph tmp/stackprof.dump > tmp/flamegraph.html
open tmp/flamegraph.html
```
