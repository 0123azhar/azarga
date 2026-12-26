# Notices

azarga is © 2026-present azhar and the azarga contributors and is released under the MIT License ([LICENSE.txt](LICENSE.txt)). The name and logo are covered separately in [TRADEMARKS.md](TRADEMARKS.md).

## Additional permission for generated output

In addition to the MIT License, the copyright holders give this permission:

Files that the templates in `plugins/game-studio/templates/`, the toolkit scripts or Studio write into your own app or game repository are yours. You may use, modify and distribute that output under any terms you choose, without including the copyright notice or permission notice of [LICENSE.txt](LICENSE.txt).

## This repository

This repository is a source snapshot. The project was developed privately from November 2026, and that earlier history is not published.

## Code and data in this repository

No third-party source code, fonts, images, audio or models are included. The Xcode and Godot project templates in `plugins/game-studio/templates/` are original and contain no third-party assets. The template `icon.svg` is an original geometric icon. The JSON and SQL fixtures in `studio/app/Tests/Fixtures/` are synthetic.

## Dependencies fetched at build time

| Component | Licence | How it is used |
| --- | --- | --- |
| [SwilChain](https://github.com/0123azhar/swilchain-public) | MIT | Swift package pinned in `studio/app/Package.resolved` and fetched by SwiftPM |

## Downloaded on your Mac, not included here

| Component | Licence | Notes |
| --- | --- | --- |
| [BAAI/bge-small-en-v1.5](https://huggingface.co/BAAI/bge-small-en-v1.5) embedding model and its WordPiece vocabulary | MIT, by its authors at the Beijing Academy of Artificial Intelligence | Optional. `studio/app/embed_model.sh` downloads it and converts it to Core ML. Any app build or disk image that bundles the converted model must include the model's MIT licence text and this attribution |
| PyTorch, Hugging Face Transformers, coremltools, NumPy | Their own licences | Installed only in a temporary virtual environment used by `embed_model.sh`. They are not redistributed |

## Tools that Studio runs but does not include

Studio and the game-studio plugin start these tools by name, or connect to them, when you have installed them: Claude Code, OpenAI Codex CLI, Gemini CLI, Xcode and its MCP server, Visual Studio Code, Godot, Git, the GitHub CLI and API, Homebrew and Cloudflare's `cloudflared`. Each one is governed by its own terms. Their names refer to those products only and do not imply any endorsement.

## Ideas borrowed from other projects

The agent workflow borrows patterns described by [gstack](https://github.com/garrytan/gstack), [gsd-core](https://github.com/open-gsd/gsd-core), [BMAD-METHOD](https://github.com/bmad-code-org/BMAD-METHOD) and [superpowers](https://github.com/obra/superpowers). Those patterns were adapted and no code was copied from those projects.
