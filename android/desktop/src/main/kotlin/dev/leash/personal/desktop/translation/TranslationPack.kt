package dev.leash.personal.desktop.translation

/** One file of a model, as Mozilla publishes it. */
internal class PackFile(val name: String, val location: String, val size: Long, val sha256: String) {
    companion object {
        const val MODEL = "model.bin"
        const val SHORTLIST = "lex.bin"
        const val VOCABULARY = "vocab.spm" // one for both languages
        const val SOURCE_VOCABULARY = "srcvocab.spm"
        const val TARGET_VOCABULARY = "trgvocab.spm"
    }
}

/** A translation model from English to one language. [name] carries its version ("en-zh-2.2") and is its folder's name. */
internal class TranslationPack(val name: String, val files: List<PackFile>) {
    val size: Long get() = files.sumOf { it.size }

    /** What the names of every version of this model start with. */
    val family: String get() = name.substringBeforeLast('-') + "-"
}
