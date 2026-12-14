import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:makki_fila/src/api/models.dart';
import 'package:makki_fila/src/app_state.dart';
import 'package:makki_fila/src/data/local_store.dart';
import 'package:makki_fila/src/screens/scan_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Al leer el ticket en la fila se muestra en grande el nombre y la opción elegida (Nicolás, 14-12-2026).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> reservaJson({String estado = 'vigente', String opcion = 'Cazuela'}) => {
        'id': 'b1', 'code': 'RES111', 'token': 'tok-ana', 'personName': 'Ana Pérez',
        'area': null, 'clientName': 'Yadran', 'selfManaged': false,
        'optionName': opcion, 'state': estado, 'consumedUtc': null, 'comment': null,
      };

  group('parseo de /api/line/consume', () {
    test('con los campos nuevos', () {
      final r = RespuestaMarca.desdeJson(
          {'status': 'Ok', 'persona': 'Ana Pérez', 'opcion': 'Pescado', 'ticket': reservaJson()},
          ResultadoMarca.ok,
          Ticket.desdeJson(reservaJson()));
      expect(r.nombre, 'Ana Pérez');
      // Manda lo que dijo el servidor, aunque la copia diga otra cosa.
      expect(r.opcionElegida, 'Pescado');
    });

    test('un servidor anterior, sin persona ni opción, sigue funcionando', () {
      final r = RespuestaMarca.desdeJson(
          {'status': 'Ok', 'ticket': reservaJson()}, ResultadoMarca.ok, Ticket.desdeJson(reservaJson()));
      expect(r.persona, isNull);
      expect(r.opcion, isNull);
      expect(r.nombre, 'Ana Pérez');
      expect(r.opcionElegida, 'Cazuela');
    });

    test('tipos inesperados se ignoran en vez de botar la lectura', () {
      final r = RespuestaMarca.desdeJson(
          {'status': 'ValeCobrado', 'persona': 12, 'opcion': {'x': 1}, 'monto': 'mil'},
          ResultadoMarca.valeCobrado,
          null);
      expect(r.nombre, isNull);
      expect(r.opcionElegida, isNull);
      expect(r.monto, isNull);
    });

    test('ticket sin reserva: hay nombre y no hay opción', () {
      final r = RespuestaMarca.desdeJson({'status': 'ValeCobrado', 'persona': 'Luis Soto', 'opcion': null},
          ResultadoMarca.valeCobrado, null);
      expect(r.nombre, 'Luis Soto');
      expect(r.opcionElegida, isNull);
    });
  });

  group('la pantalla de confirmación', () {
    Future<void> mostrar(WidgetTester tester, RespuestaMarca r, {bool enCaja = false}) =>
        tester.pumpWidget(MaterialApp(
          home: Scaffold(body: VeredictoDeMarca(respuesta: r, enCaja: enCaja)),
        ));

    String textoDe(WidgetTester tester, String clave) =>
        tester.widget<Text>(find.byKey(ValueKey(clave))).data!;

    testWidgets('pasa: nombre y opción en grande', (tester) async {
      await mostrar(
          tester,
          RespuestaMarca(ResultadoMarca.ok,
              ticket: Ticket.desdeJson(reservaJson()), persona: 'Ana Pérez', opcion: 'Cazuela'));
      expect(find.text('Puede pasar'), findsOneWidget);
      expect(textoDe(tester, 'veredicto.nombre'), 'Ana Pérez');
      expect(textoDe(tester, 'veredicto.opcion'), 'Cazuela');
      final estilo = tester.widget<Text>(find.byKey(const ValueKey('veredicto.nombre'))).style!;
      expect(estilo.fontSize, greaterThanOrEqualTo(40));
    });

    testWidgets('ya servido: también muestra nombre y opción (de la reserva si el servidor no la manda)',
        (tester) async {
      await mostrar(tester,
          RespuestaMarca(ResultadoMarca.yaConsumido, ticket: Ticket.desdeJson(reservaJson(estado: 'servido'))));
      expect(find.text('Ya fue servido'), findsOneWidget);
      expect(textoDe(tester, 'veredicto.nombre'), 'Ana Pérez');
      expect(textoDe(tester, 'veredicto.opcion'), 'Cazuela');
    });

    testWidgets('ticket sin reserva: solo el nombre y «Sin reserva»', (tester) async {
      await mostrar(tester, const RespuestaMarca(ResultadoMarca.valeCobrado, persona: 'Luis Soto'));
      expect(textoDe(tester, 'veredicto.nombre'), 'Luis Soto');
      expect(textoDe(tester, 'veredicto.opcion'), 'Sin reserva');
    });

    testWidgets('en la caja no cambia: no se habla de reservas', (tester) async {
      await mostrar(tester, const RespuestaMarca(ResultadoMarca.valeCobrado, persona: 'Luis Soto', monto: 3000),
          enCaja: true);
      expect(find.byKey(const ValueKey('veredicto.opcion')), findsNothing);
      expect(find.text('Luis Soto'), findsOneWidget);
    });

    testWidgets('un rechazo no muestra opción', (tester) async {
      await mostrar(tester, const RespuestaMarca(ResultadoMarca.qrVencido, persona: 'Ana Pérez'));
      expect(find.byKey(const ValueKey('veredicto.opcion')), findsNothing);
    });
  });

  group('con señal, contra el servidor', () {
    late HttpServer servidor;
    late Map<String, dynamic> respuesta;

    setUp(() async {
      // El binding de pruebas tapa el HTTP real; acá hace falta para hablar con el servidor de mentira.
      HttpOverrides.global = null;
      servidor = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      servidor.listen((req) async {
        if (req.uri.path == '/api/line/consume') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(respuesta));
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
          'options': [
            {'id': 'o1', 'name': 'Cazuela', 'quota': 80, 'reserved': 12},
          ],
          'tickets': [reservaJson()],
        }),
      });
    });

    tearDown(() => servidor.close(force: true));

    test('servidor nuevo: nombre y opción de la respuesta', () async {
      respuesta = {
        'status': 'Ok',
        'ticket': reservaJson(estado: 'servido', opcion: 'Pescado'),
        'persona': 'Ana Pérez',
        'opcion': 'Pescado',
      };
      final estado = AppState(LocalStore());
      await estado.iniciar();
      final r = await estado.marcar('tok-ana');
      expect(r.resultado, ResultadoMarca.ok);
      expect(r.nombre, 'Ana Pérez');
      expect(r.opcionElegida, 'Pescado');
      expect(estado.dia!.tickets.single.estado, EstadoTicket.servido);
      estado.dispose();
    });

    test('servidor anterior, sin ticket ni campos nuevos: sale de la copia del día', () async {
      respuesta = {'status': 'Ok', 'ticket': null, 'monto': null, 'valor': null};
      final estado = AppState(LocalStore());
      await estado.iniciar();
      final r = await estado.marcar('tok-ana');
      expect(r.resultado, ResultadoMarca.ok);
      expect(r.nombre, 'Ana Pérez');
      expect(r.opcionElegida, 'Cazuela');
      estado.dispose();
    });
  });
}
