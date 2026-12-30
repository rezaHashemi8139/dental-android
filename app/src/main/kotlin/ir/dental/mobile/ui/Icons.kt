package ir.dental.mobile.ui

/** The code points in assets/fonts/icons.otf, a part of Google's Material Icons. */
object Icons {
    const val ADD = 0xe047
    const val NEW_CHAT = 0xee41
    const val BACK = 0xe092
    const val SPARKS = 0xe0b7
    const val SPARKS_OUTLINED = 0xeea9
    const val CALENDAR = 0xef11
    const val CHECK = 0xe156
    const val CHECK_CIRCLE = 0xe15a
    const val NEXT = 0xe15f
    const val CLOSE = 0xe16a
    const val DELETE = 0xe1bb
    const val COMPUTER = 0xefb2
    const val DOWNLOAD = 0xeff2
    const val EDIT_CALENDAR = 0xf05ef
    const val ERROR = 0xe238
    const val EVENT_DONE = 0xf02c
    const val EVENT_OFF = 0xf02d
    const val RECORD = 0xe265
    const val CHATS = 0xf0b0
    const val SOUND = 0xe2e3
    const val PEOPLE = 0xf0d9
    const val HELP = 0xe30b
    const val HISTORY = 0xe314
    const val IMAGE = 0xf120
    const val INFO = 0xe33d
    const val FILE = 0xf12d
    const val LOCK = 0xe3b1
    const val MICROPHONE = 0xe3e4
    const val NO_CAMERA = 0xf222
    const val FIND_PERSON = 0xf280
    const val CAMERA = 0xf29b
    const val PLAY = 0xe4cb
    const val POWER_OFF = 0xf2c4
    const val QR = 0xe4f6
    const val RADIO_ON = 0xe503
    const val RADIO_OFF = 0xe504
    const val RECEIPT = 0xf2ef
    const val REFRESH = 0xe514
    const val CLOCK = 0xe556
    const val SCIENCE = 0xf33d
    const val SEND = 0xe571
    const val SETTINGS = 0xf36e
    const val STOP = 0xe606
    const val UNDO = 0xe68c
    const val UPLOAD_FILE = 0xf478
    const val UPLOAD = 0xf479
    const val HIDE = 0xf4a0
    const val SHOW = 0xf4a1
    const val WARNING = 0xe6cc
    const val NO_WIFI = 0xe6eb

    /** Those that point somewhere: turned round, as Persian reads from right to left. */
    fun isMirrored(icon: Int) = icon == BACK || icon == NEXT || icon == HELP || icon == SEND || icon == UNDO
}
