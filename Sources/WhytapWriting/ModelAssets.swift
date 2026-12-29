// Fixed release of the optional offline writing model. No weights are shipped.
// The host already provides its own layout tables and rule-based spelling rankers.
let writingAssets: [String: (size: Int, sha256: String)] = [
    "commas.safetensors": (4_891_564, "5718c9f84a2f2c38557672b1a2bc6e9290ee80fc09e3cb240982223ea067b526"),
    "cross.safetensors": (25_054_128, "4d8676b42a273213623cf403ceef8b40c91878e11e058c8c61e9f34134f71c84"),
    "en-context.idx": (2_010_544, "845b200f853be4fc4078007a3d56b84404a94c533fba30f7beb53b63380a661a"),
    "en.modern": (494344, "a0b84cf052f405c9ef55dd38e74d2a1bc8599b3a1d1c65cfbfbbf5470be1baef"),
    "grams.bin": (3_468_853, "0a6dd4777ddff8653ecf9c1cd0c25f3aea3f21eb97a8c36ccd3245629ace9ec5"),
    "language.json": (92289, "a40317aef7797967078627eaed7e680d41ebb5a94bb4fcfe9c371a78f54990c1"),
    "pairs.bin": (9_429_471, "51f44ef12182dc41b76e73fcbbbf8698dea34018468d6ac38b0ce9b445023583"),
    "pieces.bin": (1_656_135, "6d27aa3c8308044700641d4f41cdba46da70cd3fbdcfa4c575b3b9623b71c933"),
    "recognition.json": (300952, "e5802ca3595d38776a5fdacb7b5d76d8037e87eedf58336b96888364b42f2f60"),
    "ru-context.idx": (403008, "4d7c53bba293b1ff406dbf1fa283642afd4ded26e9a204a82f6e72d346c1d153"),
    "ru.forms": (1_421_028, "afc244705f589dfa1778781026b3205be390abf430ebda18ccf19a850206f708"),
    "ru.modern": (2_761_876, "983b6c8bc2df1b7d50e5de9ebd7923ea25a45c3db3f0c9291ffc1b6d0148e5ef"),
    "ru.short.json": (70511, "d0cc99be80e78fa1ccdecc5cf5d80c2240811fc69ddd3bfd3e92b23e524ae5c4"),
    "short.safetensors": (5_814_700, "38d188ff806c07c62b0a1fe538d524a39c523ded315e20cf7f3b96ec9af4ee28"),
    "short_words.json": (23724, "40793719aa0e374b8752c22c829ae0c2f2aeff5badaad4d58a4c2e68e102b2dc"),
    "terms.bin": (4_143_900, "62196dfbe885447274059e3c210a55eff6501c54650ed9467cf82998f093a284"),
    "words.bin": (11_556_563, "2bbdf657a1c62e4082ada16c57ab4b4a1241ea6ce164b7a887735cfbac400137"),
]
