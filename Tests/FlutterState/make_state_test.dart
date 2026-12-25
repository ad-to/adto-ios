import 'dart:io';

import 'package:flutter_adto/flutter_adto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'sdk_harness_test.dart' show Harness, config;

/// Writes the files of three installs with the SDK's own code.
void main() {
  final out = Platform.environment['ADTO_STATE_OUT']!;

  Future<void> save(Harness h, String name) async {
    final to = Directory('$out/$name')..createSync(recursive: true);
    for (final f in h.dir.listSync().whereType<File>()) {
      f.copySync('${to.path}/${f.uri.pathSegments.last}');
    }
  }

  Future<Harness> registered() async {
    final h = Harness();
    await h.setUp();
    h.deviceId = 'device-1';
    h.initialLink = 'https://demo.adto.app/spring';
    final sdk = FlutterAdto();
    await sdk.initialize(config);
    await h.settle();
    await sdk.identify(customerId: 'customer-1', name: 'Ada Example', email: 'ada@example.com');
    await sdk.flush();
    await h.settle();
    h.answer = (r) async => r.url.path == '/api/v1/events'
        ? http.Response('{"error":{"code":"down","message":"down","request_id":"r"}}', 503)
        : null;
    await sdk.trackEvent('level_done', data: {'level': 3, 'place': 'Zürich / "north"', 'ratio': 0.5});
    await sdk.trackConversion(revenue: 9.99, currency: 'EUR', transactionId: 't-1');
    await sdk.trackScreenView('Home');
    await sdk.flush();
    await h.settle();
    return h;
  }

  test('registered', () async {
    final h = await registered();
    await save(h, 'registered');
    await h.tearDown();
  });

  test('saved no', () async {
    final h = await registered();
    await FlutterAdto().setEnabled(false);
    await h.settle();
    await save(h, 'saved-no');
    await h.tearDown();
  });

  test('waiting install', () async {
    final h = Harness();
    await h.setUp();
    h.deviceId = 'device-1';
    h.answer = (r) async => r.url.path == '/api/v1/app-installs'
        ? http.Response('{"error":{"code":"down","message":"down","request_id":"r"}}', 503)
        : null;
    await FlutterAdto().initialize(config);
    await h.settle();
    await h.relaunch();
    await FlutterAdto().initialize(config);
    await h.settle();
    await save(h, 'waiting-install');
    await h.tearDown();
  });
}
