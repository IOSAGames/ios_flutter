import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const hostChannel = MethodChannel('ios_flutter/host');

bool get isIosRunner => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
