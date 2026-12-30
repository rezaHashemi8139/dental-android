package ir.dental.mobile.link

/** Why a link to a computer could not be opened, or broke. It never carries content: no text, name or key. */
sealed class LinkError(why: String) : Exception(why)

/** The network: the link closed, or nothing came in time. */
class LinkBroken(why: String) : LinkError(why)

/** The other side is not a valid computer of this clinic, or broke the protocol. */
class LinkRefused(why: String) : LinkError(why)
