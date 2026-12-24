package page.modex.app

import java.io.InputStream
import java.nio.ByteBuffer

internal fun fileMention(name: String): String {
    val quoted =
        if (name.any { it.isWhitespace() || it == '"' })
            "\"" + name.replace("\\", "\\\\").replace("\"", "\\\"") + "\""
        else name
    return "@$quoted "
}

/** Consume at most one draft. File providers don't have to supply a reliable size. */
internal fun readDraft(input: InputStream): String {
    val buffer = ByteArray(64_000)
    var size = 0
    while (size < buffer.size) {
        val read = input.read(buffer, size, buffer.size - size)
        if (read < 0) break
        require(read > 0)
        size += read
    }
    require(size in 1 until buffer.size)
    val value =
        Charsets.UTF_8.newDecoder()
            .decode(ByteBuffer.wrap(buffer, 0, size))
            .toString()
            .removePrefix("\ufeff")
    require(value.isNotBlank() && '\u0000' !in value)
    return value
}

internal fun insertDraft(text: String, imported: String, quotes: List<String>): String {
    val combined = if (text.isEmpty()) imported else text.trimEnd() + "\n\n" + imported
    require(
        combined.toByteArray().size < 64_000 &&
            composeMessage(combined, quotes).toByteArray().size < 64_000
    )
    return combined
}
