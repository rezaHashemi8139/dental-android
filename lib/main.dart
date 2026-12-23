import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'app_controller.dart';
import 'bridge/create_bridge.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(DentalApp(controller: AppController(createBridge())));
}
