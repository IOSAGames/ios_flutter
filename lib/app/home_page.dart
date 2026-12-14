import 'package:material_ui/material_ui.dart';

/// Initialize host business services here, independently of the platform result.
Future<void> initializeHostBusiness() async {}

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) => const Scaffold(
    backgroundColor: Colors.black,
    body: SafeArea(child: Center(child: Text('Host Home'))),
  );
}
