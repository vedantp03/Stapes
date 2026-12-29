<img src="tools/icon/icon.png" width="96" alt="Stapes icon: a red ear shaped like half a heart">

# Stapes

Stapes is a small Mac app for chatting with AI models that run on your own computer.
It is written in [Blood](https://github.com/anomalyco/blood) and uses [llama.blood](https://github.com/Heman10x-NGU/llama.blood) to run the models.
Your chats stay on your Mac: there is no account, no tracking, and no connection to anything but the engine on the same machine.

<!-- TODO: add a screenshot as docs/screenshot.png and show it here. -->

> Stapes is an early experiment.
> Blood itself is pre-alpha, so expect bugs, and don't rely on Stapes for anything important.

## Install

You need a Mac with Apple Silicon and macOS 15 or later.

1. Download `Stapes.zip` from the releases page and unzip it. <!-- TODO: link to the first release -->
2. Move `Stapes.app` to your Applications folder and open it.
3. macOS stops the first open, because Stapes is not notarized by Apple.
   Go to System Settings > Privacy & Security, scroll down, and click **Open Anyway**.

You only do step 3 once per download.
If you would rather not trust a download, [build it yourself](#build-from-source).

## Use

1. Open the model list and pick a model.
2. Type a message and send it.

Stapes finds the models you already downloaded with LM Studio.
It also looks in `~/.stapes/models`, where you can put GGUF files yourself.
It only reads model files, and never changes or deletes them.

Stapes doesn't download models.
If you have none, get one with LM Studio or from Hugging Face, such as a `Q4_K_M` file of Qwen3 4B or Llama 3.2 3B.

While a model is running, **Local server** at the bottom left shows an address where other apps on your Mac can use it too.
It speaks the OpenAI chat format, and the address changes each time the engine starts.

## Let a model work on your files

A new chat can have a project folder.
In that chat the model can list and read the text files in the folder, and ask to create or edit them.

- **You see every change first.**
  Nothing is written until you click **Allow** on that change.
- **It stays in the folder.**
  Paths that lead anywhere else are refused, and so are links and hidden files such as `.git` and `.env`.
- **It can't delete files or run commands.**
  You run what it makes yourself.
- **There is no undo.**
  Use a folder that is under version control, or a copy.

Use Qwen3 4B or larger for this.
Over four rounds of five tiny projects, Qwen3 4B passed all 40 checks and Qwen3 0.6B passed 12.
Even so, models make mistakes, so read a change before you allow it.
The folder belongs to that one chat, and a new chat starts without one.

## Which models work

A model needs all of these:

- a **GGUF** file,
- the **`llama`** or **`qwen3`** architecture,
- the vocabulary of Llama 3 or Qwen, so Llama 2 and Mistral files don't run,
- a size of about 8B or smaller: Qwen3 14B and 32B and Llama 70B don't run,
- weights in `Q4_0`, `Q4_1`, `Q4_K`, `Q6_K`, `Q8_0`, `F16` or `BF16`.
  `Q4_K_M` files are fine.

llama.blood's author checked Llama 3.2 (1B and 3B), Llama 3.1 (8B) and Qwen3 (0.6B and 4B) on Macs.
Models that can't run still appear in the list, with the reason.

## Limits

- LM Studio can also download models in Apple's MLX format.
  Those are not GGUF files, so Stapes doesn't show them.
- Gemma, Mistral and mixture-of-experts models don't run yet.
- If you moved LM Studio's models to another folder, Stapes doesn't find them there.
- Text only: no images.
- In a folder, a model takes at most 16 steps for one message, and a file has to fit in one reply of about 3,000 tokens.
- One reply at a time.
- Replies are not faster than in other apps.
  In [llama.blood's own benchmarks](https://github.com/Heman10x-NGU/llama.blood#benchmarks), llama.cpp is ahead when one person chats.
- The whole model has to fit in memory next to your other apps.

## Size and speed

| | Stapes | How it was measured |
|---|---|---|
| Size on disk, with the engine | 4.8 MB | `du` on `Stapes.app` |
| Launch until the window is on screen | 0.30 s | median of 5 warm launches |
| Memory when idle, no model loaded | 150 MB | physical footprint, as in Activity Monitor, after 10 seconds |

These are for version 0.1.0 on an M3 Pro with 18 GB, running macOS 27.2.1.
Run `tools/measure.sh /Applications/Stapes.app` to repeat this on your Mac.
The script explains each method at the top.
With a model loaded, add the size of the model file: macOS leaves it out of an app's memory number when the file is mapped, as it is here.

## Build from source

You need [Blood 0.0.25](https://github.com/anomalyco/blood) and Apple's command line tools, version 16.3 or later (`xcode-select --install`).
Run these commands in a clone of this repository.

First get the engine and check the download:

```sh
mkdir -p build && cd build
curl -LO https://github.com/Heman10x-NGU/llama.blood/releases/download/v1.0.0/llama-blood-server-macos-arm64
curl -LO https://github.com/Heman10x-NGU/llama.blood/releases/download/v1.0.0/SHA256SUMS.txt
shasum -a 256 --ignore-missing -c SHA256SUMS.txt
cd ..
```

You can also [build the engine](https://github.com/Heman10x-NGU/llama.blood#quick-start) yourself.
Then make the app:

```sh
blood pkg fetch
blood build app.main --release -o build/stapes
tools/bundle.sh build/stapes ~/Applications build/llama-blood-server-macos-arm64
open ~/Applications/Stapes.app
```

macOS doesn't stop an app that you built yourself, so there is no **Open Anyway** step.
The exception is a folder that iCloud Drive syncs, often the Desktop and Documents: macOS treats an app made there as a download.
`blood test` runs the tests, and `tools/icon/make.sh` draws the icon again.

## How it is put together

Stapes is two programs.
The app draws the window, saves chats and finds models.
The engine, `llama-blood-server`, loads one model and writes the replies.
The app starts the engine, talks to it over HTTP on `127.0.0.1`, and stops it when you quit.

Inside the app, small packages each do one job, and only `app` joins them together.
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) describes them.

## Credits

- [Blood](https://github.com/anomalyco/blood) by Anomaly: the language, its standard library and the `ui` package that draws the window.
- [llama.blood](https://github.com/Heman10x-NGU/llama.blood) by Hemant: the engine that runs the models.

Both are MIT licensed.
[THIRD-PARTY.md](THIRD-PARTY.md) has the notices.

Stapes is an independent project.
It is not connected to or endorsed by LM Studio, Anomaly, or the authors of llama.blood.

## License

MIT. See [LICENSE](LICENSE).
