# Third-party notices

Yap includes or downloads the following third-party software and models. Their license texts are in
[`ThirdPartyLicenses/`](ThirdPartyLicenses/); the app carries this file and that folder in
`Yap.app/Contents/Resources/`.

## Built into Yap

### FluidAudio

- Source: https://github.com/FluidInference/FluidAudio (v0.18.6, Swift package, the `TTS` trait)
- Copyright FluidInference
- License: Apache License 2.0, see [`ThirdPartyLicenses/Apache-2.0.txt`](ThirdPartyLicenses/Apache-2.0.txt)
- Used for: running Kokoro on the Neural Engine, and its English text frontend (text to phonemes).

### fastcluster (part of FluidAudio)

- Source: https://danifold.net/fastcluster.html
- © 2011 Daniel Müllner; changes from version 1.1.24 on © Google Inc.
- License: BSD 2-Clause, see [`ThirdPartyLicenses/fastcluster-BSD-2-Clause.md`](ThirdPartyLicenses/fastcluster-BSD-2-Clause.md)
- Compiled in with FluidAudio; Yap does not use it.

## Downloaded on first use

Yap doesn't ship these files. When Kokoro is on, FluidAudio downloads them once from Hugging Face into
`~/.cache/fluidaudio/`.

### Kokoro-82M

- Model: https://huggingface.co/hexgrad/Kokoro-82M (weights and voice packs)
- Author: hexgrad
- License: Apache License 2.0

### Kokoro Core ML conversion

- Model: https://huggingface.co/FluidInference/kokoro-82m-coreml (`ANE-v3`)
- Copyright FluidInference
- License: Apache License 2.0
- Its generator is adapted from https://github.com/mattmireles/kokoro-coreml (Apache License 2.0). The notice
  FluidInference asks to keep is in [`ThirdPartyLicenses/KokoroANE-v3-NOTICE.txt`](ThirdPartyLicenses/KokoroANE-v3-NOTICE.txt).

### Misaki English lexicon

- Source: https://github.com/hexgrad/misaki
- Author: hexgrad
- License: Apache License 2.0
- Used for: English pronunciation (`us_lexicon_cache.json`, prepared by FluidInference). Words missing from the
  lexicon go to FluidInference's G2P model (`G2PEncoder`, `G2PDecoder`), which comes with the Core ML conversion
  above.

## Not part of Yap

Parrot (https://github.com/rishiskhare/parrot, MIT) gave the idea of using Kokoro. Yap uses none of its code.
