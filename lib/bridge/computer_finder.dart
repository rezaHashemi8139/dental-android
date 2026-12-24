import 'dart:async';

import 'package:bonsoir/bonsoir.dart';

/// Where computers may be listening, as "192.168.1.5:47616", in the order they appeared. Only a hint from the
/// network: the client (link/computers.dart) drops every address outside it, and trusts a computer only after its handshake.
abstract interface class ComputerFinder {
  List<String> get addresses;

  /// Looks for computers until [stop]; [changed] is called when [addresses] changed.
  Future<void> start(void Function() changed);

  Future<void> stop();
}

/// Finds the presence records of the clinic's computers with Android's own service (FR-1, FR-2). Their names are
/// random and are not shown.
class PresenceFinder implements ComputerFinder {
  static const _type = '_dentalphone._tcp';

  final Map<String, List<String>> _found = {};
  BonsoirDiscovery? _discovery;
  StreamSubscription<BonsoirDiscoveryEvent>? _events;

  @override
  List<String> get addresses => [for (final addresses in _found.values) ...addresses];

  @override
  Future<void> start(void Function() changed) async {
    await stop();
    // Its log would name every computer it sees (RC-7).
    final discovery = _discovery = BonsoirDiscovery(type: _type, printLogs: false);
    await discovery.initialize();
    // Stopped meanwhile.
    if (_discovery != discovery) return;
    _events = discovery.eventStream?.listen((event) {
      switch (event) {
        case BonsoirDiscoveryServiceFoundEvent(:final service):
          unawaited(service.resolve(discovery.serviceResolver).catchError((Object _) {}));
        case BonsoirDiscoveryServiceResolvedEvent(:final service) ||
            BonsoirDiscoveryServiceUpdatedEvent(:final service):
          _found[service.name] = [for (final address in service.hostAddresses) '$address:${service.port}'];
          changed();
        case BonsoirDiscoveryServiceLostEvent(:final service):
          if (_found.remove(service.name) != null) changed();
        default:
          break;
      }
    }, onError: (Object _) {});
    await discovery.start();
  }

  @override
  Future<void> stop() async {
    final discovery = _discovery;
    _discovery = null;
    _found.clear();
    await _events?.cancel();
    _events = null;
    if (discovery != null && !discovery.isStopped) await discovery.stop();
  }
}
