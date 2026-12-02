---
name: chatgpt-learning-content-generation
description: Build or use the portable WP-32.8.1 ChatGPT Learning Content Generation Kit to produce validated .learning.json sidecars without a Flutter project or AI API.
---

Read AGENTS.md, docs/agent/wp-32-learning-content-spec.md and tool/chatgpt_learning_kit/{README,SKILL,PROMPT}.md. The engine reuses the canonical Dart parser, schema, validator and batch contract. Never invent offsets or hashes.

Distribution: run python3 tool/chatgpt_learning_kit/build_kit.py --out NEW_ZIP, then python3 tool/chatgpt_learning_kit/test_kit.py --zip NEW_ZIP --fixture-out test/fixtures/learning_content/chatgpt_kit.synthetic.learning.json. Existing synthetic fixture must match unless an intentional contract change is reviewed. Run Flutter format/analyze/test.

For selected authorized SRT, use extracted kit with Python/Node: check, prepare, candidate generation, assemble, substantive linguistic review, publish --dry-run, publish, validate. Never upload private source elsewhere, publish unapproved drafts, overwrite differing outputs or call a paid API. If runtime unavailable, report blocked.
