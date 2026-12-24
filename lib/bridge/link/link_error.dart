/// Why a link to a computer could not be opened, or broke. It never carries content: no text, name or key.
sealed class LinkError implements Exception {
  const LinkError(this.why);

  final String why;

  @override
  String toString() => '$runtimeType($why)';
}

/// The network: the link closed, or nothing came in time.
class LinkBroken extends LinkError {
  const LinkBroken(super.why);
}

/// The other side is not a valid computer of this clinic, or broke the protocol.
class LinkRefused extends LinkError {
  const LinkRefused(super.why);
}
