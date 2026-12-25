/// What Windows or Android runs or installs when it is opened: not sent and not taken. The desktop's list
/// (`phone-protocol`, files.rs).
const _programs = {
  'aab', 'apk', 'apkm', 'apks', 'appinstaller', 'application', 'appx', 'appxbundle', 'bat', 'chm', 'cmd', 'com', //
  'cpl', 'dll', 'exe', 'gadget', 'hta', 'inf', 'iso', 'jar', 'js', 'jse', 'lnk', 'msc', 'msh', 'msi', 'msix', //
  'msixbundle', 'msp', 'mst', 'pif', 'ps1', 'psd1', 'psm1', 'reg', 'scf', 'scr', 'sys', 'url', 'vb', 'vbe', 'vbs', //
  'vhd', 'vhdx', 'ws', 'wsf', 'wsh',
};

const _maxLength = 120;

/// Line ends and other control characters, those that turn the reading direction (they can make `exe.gpj` look like a
/// photo), and what no folder takes. The half space of Persian names stays.
final _unwanted = RegExp('[\u0000-\u001f\u007f-\u009f\u200e\u200f\u2028-\u202e\u2066-\u2069\ufeff]');
final _notInNames = RegExp(r'[/\\:*?"<>|]');
final _end = RegExp(r'[.\s]+$');

/// [name] from another device as the name of one file, to show and to save under.
String fileName(String name) {
  var clean = name.replaceAll(_unwanted, '').replaceAll(_notInNames, '_').trim().replaceAll(_end, '');
  if (clean.runes.length > _maxLength) {
    // The end says what kind of file it is.
    final letters = clean.runes.toList();
    clean = String.fromCharCodes([...letters.take(_maxLength - 21), 0x2026, ...letters.skip(letters.length - 20)]);
  }
  return clean.isEmpty ? 'file' : clean;
}

/// Whether a file of this name is a program or a script.
bool isProgram(String name) {
  final clean = fileName(name);
  final dot = clean.lastIndexOf('.');
  return dot >= 0 && _programs.contains(clean.substring(dot + 1).trim().toLowerCase());
}
