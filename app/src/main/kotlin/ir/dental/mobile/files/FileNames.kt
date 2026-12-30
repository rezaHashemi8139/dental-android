package ir.dental.mobile.files

/**
 * What Windows or Android runs or installs when it is opened: not sent and not taken. The desktop's list (`phone-protocol`,
 * files.rs).
 */
private val programs = (
    "aab apk apkm apks appinstaller application appx appxbundle bat chm cmd com cpl dll exe gadget hta inf iso jar js jse lnk " +
        "msc msh msi msix msixbundle msp mst pif ps1 psd1 psm1 reg scf scr sys url vb vbe vbs vhd vhdx ws wsf wsh"
    ).split(' ').toSet()

private const val MAX_LENGTH = 120
private const val KEPT_END = 20

/**
 * Line ends and other control characters, those that turn the reading direction (they can make `exe.gpj` look like a photo), and
 * what no folder takes. The half space of Persian names stays.
 */
private val unwanted = Regex("[\\u0000-\\u001f\\u007f-\\u009f\\u200e\\u200f\\u2028-\\u202e\\u2066-\\u2069\\ufeff]")
private val notInNames = Regex("[/\\\\:*?\"<>|]")
private val end = Regex("[.\\s]+$")

/** [name] from another device as the name of one file, to show and to save under. */
fun fileName(name: String): String {
    val clean = name.replace(unwanted, "").replace(notInNames, "_").trim().replace(end, "")
    val length = clean.codePointCount(0, clean.length)
    if (length > MAX_LENGTH) {
        // The end says what kind of file it is.
        return clean.substring(0, clean.offsetByCodePoints(0, MAX_LENGTH - KEPT_END - 1)) + "…" +
            clean.substring(clean.offsetByCodePoints(0, length - KEPT_END))
    }
    return clean.ifEmpty { "file" }
}

/** Whether a file of this name is a program or a script. */
fun isProgram(name: String): Boolean = fileName(name).substringAfterLast('.', "").trim().lowercase() in programs
