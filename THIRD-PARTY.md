# Third-party software and models

Hushbat Open is Apache-2.0. The parts below belong to others and keep their own terms.

## Swift packages

Licences were read from the licence file of each pinned release.

| Package | Version | Licence | Copyright |
|---|---|---|---|
| [argmax-oss-swift](https://github.com/argmaxinc/argmax-oss-swift) (WhisperKit) | 1.1.1 | MIT | 2024 argmax, inc. |
| [FluidAudio](https://github.com/FluidInference/FluidAudio) | 0.18.4 | Apache-2.0 | FluidInference |

argmax-oss-swift includes files derived from swift-transformers (Apache-2.0, Copyright 2022 Hugging Face SAS); see its `NOTICES` file.

These two bring in one more package (version in `Package.resolved`): [swift-argument-parser](https://github.com/apple/swift-argument-parser), Apache-2.0.

## Speech models

Models are not part of this repository. The model store downloads a model only when the host app asks to install it, from the pinned revision in the model manifest, and checks every file against a recorded hash. Each model is used under its owner's terms.

| Model | Used for | Licence | Based on |
|---|---|---|---|
| [FluidInference/nemotron-speech-streaming-en-0.6b-coreml](https://huggingface.co/FluidInference/nemotron-speech-streaming-en-0.6b-coreml) | Live text while speaking (English) | [NVIDIA Open Model License](https://www.nvidia.com/en-us/agreements/enterprise-software/nvidia-open-model-license/) | nvidia/nemotron-speech-streaming-en-0.6b |
| [FluidInference/parakeet-ultra-coreml](https://huggingface.co/FluidInference/parakeet-ultra-coreml) | Final text, 25 European languages | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | moondream/parakeet-ultra |
| [argmaxinc/whisperkit-coreml](https://huggingface.co/argmaxinc/whisperkit-coreml) | Whisper large-v3-turbo, selectable | MIT | [openai/whisper-large-v3-turbo](https://huggingface.co/openai/whisper-large-v3-turbo) (MIT) |

The NVIDIA Open Model License is not an open-source licence. Read it before you install that model.
