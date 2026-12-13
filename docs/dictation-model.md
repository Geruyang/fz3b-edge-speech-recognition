# Qwen3-1.7B Dictation Polish

本地听写整理使用 [liangyue36 发布的 LoRA v2.1 + DPO 量化模型](https://huggingface.co/liangyue36/qwen3-1.7b-dictation-polish-GGUF/tree/cb88e5c04aa523699d26231276bc8c14653b893d)，基于 [Qwen/Qwen3-1.7B](https://huggingface.co/Qwen/Qwen3-1.7B)。模型仓库声明采用 [Apache License 2.0](../LICENSE)。本机使用发布的原始 GGUF 和配套提示词，未改动其内容。

| 文件 | SHA-256 |
| --- | --- |
| qwen3-1.7b-lora-v2_1-dpo-q6_k.gguf | b9cfc99f576437a231fb7c7b35821b1a6d3b5d9d90188db542a323c15bc4cd7f |
| system_prompt.txt | 8ee9ddc2469227f1981f1a34ada77520249febefdb3203f05e399c39ac898f0e |

用于识别后的本地文本校对。模型可能改错同音人名、数字或术语，请以录音和保留的原稿为准。旧模型需自行准备并放入 qwen 目录。需要使用旧模型时，启动前在对应终端设置 `$env:FZ3B_POLISH_MODEL = 'legacy'`，关闭该终端后恢复默认。
