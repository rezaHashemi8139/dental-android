// The public half of the server's signing key, fixed when the app is built (MC-7), with `--dart-define`. Which one:
// - normal builds: DENTAL_SIGNING_PUBLIC_KEY, or the development key in a debug build;
// - the trial build (TRIAL_BUILD=true): DENTAL_TRIAL_PUBLIC_KEY, a key pair made for that trial only;
// - the personal build (PERSONAL_BUILD=true): the development key, always (SEC-060).
//
// Anything else does not compile: a normal build with a trial key, a trial build with a key that is not listed here, a release
// without a key, a release or trial build with the development key (SEC-024, T-4), or a personal build that is also a trial or
// names a key. android/app/build.gradle.kts reads [_development] here and looks for it in the packed app.
import 'dart:convert';
import 'dart:typed_data';

/// The development server's public key, as in the desktop's `auth.rs`.
const _development = 'Uiy7cmF7oPw2nz1EKN5Hyk1lKZyxniSRF6UBkGiOuAA=';

/// The public key of the trial server: a trial build takes only this one, and a normal build never.
const _trialServer = 'N72j5NFNAyeScUyDkL51DSRPP6zCgK9LWuTGfTUR74U=';

/// Signs what a computer in demo mode says of itself, and is public on purpose: it proves nothing but "this is a demo"
/// (demo.rs of the desktop's crate `phone-protocol`). It opens certificates of [demoUsername] only.
const _demo = 'EDDlSehzhQ7zpPyRctBlZaOGSKTW/tUQ4s2ztsQW36g=';
const demoUsername = 'demo';

/// The only password a computer in demo mode is sent.
const demoPassword = 'demo';

Uint8List demoKey() => base64.decode(_demo);

const _trial = bool.fromEnvironment('TRIAL_BUILD');
const _personal = bool.fromEnvironment('PERSONAL_BUILD');

/// Debug builds only: they alone take the development key without being asked.
const _debug = !bool.fromEnvironment('dart.vm.product') && !bool.fromEnvironment('dart.vm.profile');

const _trialKey = String.fromEnvironment('DENTAL_TRIAL_PUBLIC_KEY');
const _signingKey = String.fromEnvironment('DENTAL_SIGNING_PUBLIC_KEY');

const _key = _trial
    ? _trialKey
    : _personal
    ? _development
    : _signingKey != ''
    ? _signingKey
    : _debug
    ? _development
    : '';

// A false condition divides by zero, which no compiler accepts in a constant: unlike an assert, in every build mode.
const _aKeyIsNamed = 1 ~/ (_key != '' ? 1 : 0);
const _is32BytesInBase64 = 1 ~/ (_key.length == 44 ? 1 : 0);
const _developmentKeyIsAllowed = 1 ~/ (_key != _development || _personal || (_debug && !_trial) ? 1 : 0);
const _trialKeyOnlyInTheTrial = 1 ~/ ((_key == _trialServer) == _trial && (_trialKey == '' || _trial) ? 1 : 0);
const _onlyOneKind = 1 ~/ (!(_trial && (_personal || _signingKey != '')) && !(_personal && _signingKey != '') ? 1 : 0);

const _checked =
    _aKeyIsNamed + _is32BytesInBase64 + _developmentKeyIsAllowed + _trialKeyOnlyInTheTrial + _onlyOneKind == 5;

Uint8List serverKey() {
  final key = _checked ? base64.decode(_key) : Uint8List(0);
  if (key.length != 32) throw StateError('the server key is not 32 bytes');
  return key;
}
