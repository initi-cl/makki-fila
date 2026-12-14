import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:makki_fila/src/api/models.dart';
import 'package:makki_fila/src/app_state.dart';
import 'package:makki_fila/src/data/local_store.dart';
import 'package:makki_fila/src/screens/scan_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// El ticket de una empresa con «solo por QR en la caja» no se cobra tecleando su código: el servidor responde
/// `SoloPorQr` y la tablet lo dice claro, en vez de «Ticket desconocido» (core, 14-12-2026).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('con señal, contra el servidor', () {
    late HttpServer servidor;

    setUp(() async {
      HttpOverrides.global = null;
      servidor = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      servidor.listen((req) async {
        if (req.uri.path == '/api/line/consume') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'status': 'SoloPorQr',
              'ticket': null,
              'persona': 'Ana Pérez',
              'mensaje': 'El ticket de su empresa entra solo escaneando su QR con el lector, no tecleando el código.',
            }));
        } else {
          req.response.statusCode = 503;
        }
        await req.response.close();
      });
      SharedPreferences.setMockInitialValues({
        'baseUrl': 'http://127.0.0.1:${servidor.port}',
        'deviceToken': 'mk_de_prueba',
        'operador': 'Raquel',
        'modoMeson': 'fila',
        'diaCache': jsonEncode({
          'date': '2026-12-14',
          'unitName': 'Casino Bernardino',
          'status': 'publicada',
          'notes': null,
          'options': [],
          'tickets': [],
        }),
      });
    });

    tearDown(() => servidor.close(force: true));

    test('SoloPorQr se reconoce: no es «ticket desconocido»', () async {
      final estado = AppState(LocalStore());
      await estado.iniciar();
      final r = await estado.marcar('ABC123');
      expect(r.resultado, ResultadoMarca.soloPorQr);
      estado.dispose();
    });
  });

  testWidgets('la pantalla pide escanear el QR', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
          body: VeredictoDeMarca(respuesta: RespuestaMarca(ResultadoMarca.soloPorQr, persona: 'Ana Pérez'), enCaja: true)),
    ));
    expect(find.text('Escanee el QR del ticket'), findsOneWidget);
    expect(find.textContaining('no tecleando el código'), findsOneWidget);
  });
}
