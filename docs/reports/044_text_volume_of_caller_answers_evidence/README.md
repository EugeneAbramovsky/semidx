# Evidence: Text Volume Of Caller Answers

Owned by [report 044](../044_text_volume_of_caller_answers.md).

- `measure.ts`: the measurement, for Bun and ripgrep.
- `dubbo_df9c5e1.jsonl`: its output, one line per group. `methods` is the size of
  the group and `all_methods` of all groups together; `asked` is the sample.
  The character and line fields are medians over the sample.
  `semidx_characters` is the answer with `limit` and `mention_limit` raised to
  500, `semidx_characters_default_limits` the answer to a plain call.
  `semidx_shorter` counts the methods for which the raised-limit answer is
  shorter than the text search, `cut_by_default_limits` those whose plain answer
  was cut.
