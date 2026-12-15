import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:makki_fila/src/api/models.dart';
import 'package:makki_fila/src/app_state.dart';
import 'package:makki_fila/src/data/local_store.dart';
import 'package:makki_fila/src/screens/list_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// La gente de empresas acreditadas también aparece en la lista y se marca con un toque
/// (Nicolás, 15-12-2026). En su fila se ve si la reserva tiene ticket (`tieneTicket`).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// [tieneTicket]: `true`/`false` como lo manda el servidor nuevo; `_falta` = servidor anterior,
  /// que no manda el campo.
  Map<String, dynamic> reserva(String id, String nombre, String empresa,
      {bool acreditada = false, Object? tieneTicket = _falta, String estado = 'vigente'}) {
    final j = <String, dynamic>{
      'id': id, 'code': 'C${id.toUpperCase()}000'.substring(0, 6), 'token': 'tok-$id',
      'personName': nombre, 'area': null, 'clientName': empresa, 'selfManaged': acreditada,
      'optionName': 'Cazuela', 'state': estado, 'consumedUtc': null, 'comment': null,
    };
    if (tieneTicket != _falta) j['tieneTicket'] = tieneTicket;
    return j;
  }

  List<Map<String, dynamic>> tresReservas() => [
        reserva('a1', 'Ana Pérez', 'Yadran', acreditada: true, tieneTicket: true),
        reserva('b2', 'Bruno Díaz', 'Yadran', acreditada: true, tieneTicket: false),
        // Contrato del servidor: a quien no necesita ticket (una abierta) le manda null.
        reserva('c3', 'Carla Soto', 'Sealand', tieneTicket: null),
      ];

  Map<String, Object> preferencias(List<Map<String, dynamic>> tickets, {String? baseUrl}) => {
        if (baseUrl != null) 'baseUrl': baseUrl,
        if (baseUrl != null) 'deviceToken': 'mk_de_prueba',
        'operador': 'Raquel',
        'modoMeson': 'fila',
        'diaCache': jsonEncode({
          'date': '2026-12-15',
          'unitName': 'Casino Bernardino',
          'status': 'publicada',
          'notes': null,
          'options': [
            {'id': 'o1', 'name': 'Cazuela', 'quota': 80, 'reserved': 3},
          ],
          'tickets': tickets,
        }),
      };

  /// Cuenta que muestra la burbuja de un filtro.
  String cuentaDe(WidgetTester tester, String filtro) {
    final fila = find.ancestor(of: find.text(filtro), matching: find.byType(Row)).first;
    final textos = find.descendant(of: fila, matching: find.byType(Text));
    return tester.widgetList<Text>(textos).map((t) => t.data).last!;
  }

  /// Alterna cuadros de la prueba con tiempo real: el diálogo se cierra en el reloj de mentira y
  /// la respuesta del socket llega por el de verdad. Corta cuando [listo] se cumple.
  Future<void> dejarCorrerLaRed(WidgetTester tester, bool Function() listo) async {
    for (var i = 0; i < 100 && !listo(); i++) {
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Finder filaDe(String nombre) =>
      find.ancestor(of: find.text(nombre), matching: find.byType(ListTile));

  group('parseo de tieneTicket', () {
    test('true, false, ausente y tipo raro', () {
      expect(Ticket.desdeJson(reserva('a1', 'A', 'Y', tieneTicket: true)).tieneTicket, isTrue);
      expect(Ticket.desdeJson(reserva('a1', 'A', 'Y', tieneTicket: false)).tieneTicket, isFalse);
      expect(Ticket.desdeJson(reserva('a1', 'A', 'Y')).tieneTicket, isNull);
      expect(Ticket.desdeJson(reserva('a1', 'A', 'Y', tieneTicket: 'si')).tieneTicket, isNull);
      expect(Ticket.desdeJson(reserva('a1', 'A', 'Y', tieneTicket: 1)).tieneTicket, isNull);
      expect(Ticket.desdeJson(reserva('a1', 'A', 'Y', tieneTicket: null)).tieneTicket, isNull);
    });

    test('sobrevive a la copia guardada', () {
      final t = Ticket.desdeJson(reserva('b2', 'B', 'Y', acreditada: true, tieneTicket: false));
      final otra = Ticket.desdeJson(jsonDecode(jsonEncode(t.aJson())) as Map<String, dynamic>);
      expect(otra.tieneTicket, isFalse);
      expect(otra.acreditada, isTrue);
      final vieja = Ticket.desdeJson(
          jsonDecode(jsonEncode(Ticket.desdeJson(reserva('a1', 'A', 'Y')).aJson())) as Map<String, dynamic>);
      expect(vieja.tieneTicket, isNull);
    });
  });

  group('la lista', () {
    Future<AppState> abrir(WidgetTester tester, List<Map<String, dynamic>> tickets) async {
      // Sin enrolar: la lista sale de la copia guardada y no hay red que esperar.
      SharedPreferences.setMockInitialValues(preferencias(tickets));
      final estado = AppState(LocalStore());
      await tester.runAsync(estado.iniciar);
      await tester.binding.setSurfaceSize(const Size(1000, 900));
      await tester.pumpWidget(MaterialApp(home: ListScreen(estado: estado)));
      await tester.pump();
      return estado;
    }

    testWidgets('acreditadas con y sin ticket y una abierta: las tres se ven, con su marca',
        (tester) async {
      final estado = await abrir(tester, tresReservas());

      expect(find.text('Ana Pérez'), findsOneWidget);
      expect(find.text('Bruno Díaz'), findsOneWidget);
      expect(find.text('Carla Soto'), findsOneWidget);
      expect(find.textContaining('no salen acá'), findsNothing);

      expect(find.descendant(of: filaDe('Ana Pérez'), matching: find.text('con ticket')), findsOneWidget);
      expect(find.descendant(of: filaDe('Ana Pérez'), matching: find.text('sin ticket')), findsNothing);
      expect(find.descendant(of: filaDe('Bruno Díaz'), matching: find.text('sin ticket')), findsOneWidget);
      // La abierta no lleva marca: no necesita ticket y el servidor le manda null.
      expect(find.descendant(of: filaDe('Carla Soto'), matching: find.textContaining('ticket')),
          findsNothing);
      // Nadie lleva el antiguo «con QR».
      expect(find.text('con QR'), findsNothing);

      // «sin ticket» en color de advertencia, «con ticket» discreto.
      final sin = tester.widget<Text>(find.text('sin ticket'));
      final con = tester.widget<Text>(find.text('con ticket'));
      expect(sin.style!.color, const Color(0xFFB45309));
      expect(con.style!.color, isNot(const Color(0xFFB45309)));

      // Las tres se marcan con el mismo botón.
      expect(find.widgetWithText(FilledButton, 'Marcar'), findsNWidgets(3));

      // Los contadores incluyen a las acreditadas.
      expect(cuentaDe(tester, 'Por servir'), '3');
      expect(cuentaDe(tester, 'Todos'), '3');
      expect(cuentaDe(tester, 'Servidos'), '0');

      // Se buscan como cualquiera, también por empresa.
      await tester.enterText(find.byType(TextField), 'yadran');
      await tester.pump();
      expect(find.text('Ana Pérez'), findsOneWidget);
      expect(find.text('Bruno Díaz'), findsOneWidget);
      expect(find.text('Carla Soto'), findsNothing);

      estado.dispose();
      await tester.binding.setSurfaceSize(null);
    });

    testWidgets('por empresa: las acreditadas van en el grupo de su empresa', (tester) async {
      final estado = await abrir(tester, tresReservas());
      await tester.tap(find.text('Por empresa'));
      await tester.pump();
      expect(find.text('Yadran'), findsOneWidget);
      expect(find.text('Sealand'), findsOneWidget);
      // Encabezado de Yadran con sus dos acreditadas.
      final yadran = find.ancestor(of: find.text('Yadran'), matching: find.byType(Row)).first;
      expect(find.descendant(of: yadran, matching: find.text('2')), findsOneWidget);
      estado.dispose();
      await tester.binding.setSurfaceSize(null);
    });

    testWidgets('servidas y anuladas acreditadas cuentan en sus filtros', (tester) async {
      final estado = await abrir(tester, [
        ...tresReservas(),
        reserva('d4', 'Diego Ruiz', 'Yadran', acreditada: true, tieneTicket: true, estado: 'servido'),
        reserva('e5', 'Elsa Mora', 'Yadran', acreditada: true, tieneTicket: true, estado: 'anulado'),
      ]);
      expect(cuentaDe(tester, 'Por servir'), '3');
      expect(cuentaDe(tester, 'Servidos'), '1');
      expect(cuentaDe(tester, 'Anulados'), '1');
      expect(cuentaDe(tester, 'Todos'), '4');
      estado.dispose();
      await tester.binding.setSurfaceSize(null);
    });

    testWidgets('acreditada con tieneTicket null explícito (no necesita ticket): sin marca, se marca',
        (tester) async {
      // Contrato del servidor: null cuando la reserva no necesita ticket (invitado de empresa,
      // emisor AlReservar, mixta sin ficha…); true/false solo cuando lo necesita.
      final estado = await abrir(tester, [
        reserva('a1', 'Ana Pérez', 'Yadran', acreditada: true, tieneTicket: true),
        reserva('g7', 'Gina Invitada', 'Yadran', acreditada: true, tieneTicket: null),
      ]);
      expect(find.text('Gina Invitada'), findsOneWidget);
      expect(find.descendant(of: filaDe('Gina Invitada'), matching: find.textContaining('ticket')),
          findsNothing);
      expect(find.descendant(of: filaDe('Gina Invitada'), matching: find.widgetWithText(FilledButton, 'Marcar')),
          findsOneWidget);
      expect(cuentaDe(tester, 'Por servir'), '2');
      estado.dispose();
      await tester.binding.setSurfaceSize(null);
    });

    testWidgets('servidor anterior (sin tieneTicket): la acreditada se ve, sin marca', (tester) async {
      final estado = await abrir(tester, [
        reserva('a1', 'Ana Pérez', 'Yadran', acreditada: true),
        reserva('c3', 'Carla Soto', 'Sealand'),
      ]);
      expect(find.text('Ana Pérez'), findsOneWidget);
      expect(find.textContaining('ticket'), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Marcar'), findsNWidgets(2));
      expect(cuentaDe(tester, 'Por servir'), '2');
      estado.dispose();
      await tester.binding.setSurfaceSize(null);
    });
  });

  group('con señal, contra el servidor', () {
    late HttpServer servidor;
    late List<Map<String, dynamic>> consumos;
    late Map<String, dynamic> Function(String ticket) responder;

    setUp(() async {
      // El binding de pruebas tapa el HTTP real; acá hace falta para hablar con el servidor de mentira.
      HttpOverrides.global = null;
      consumos = [];
      responder = (_) => {'status': 'Ok'};
      servidor = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      servidor.listen((req) async {
        if (req.uri.path == '/api/line/consume' && req.method == 'POST') {
          final cuerpo = jsonDecode(await utf8.decodeStream(req)) as Map<String, dynamic>;
          consumos.add(cuerpo);
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(responder(cuerpo['ticket'] as String)));
        } else {
          // /session, /today y /sync no contestan: la copia guardada es la que manda.
          req.response.statusCode = 503;
        }
        await req.response.close();
      });
    });

    tearDown(() => servidor.close(force: true));

    Future<AppState> abrir(WidgetTester tester, List<Map<String, dynamic>> tickets) async {
      SharedPreferences.setMockInitialValues(
          preferencias(tickets, baseUrl: 'http://127.0.0.1:${servidor.port}'));
      final estado = AppState(LocalStore());
      await tester.runAsync(estado.iniciar);
      await tester.binding.setSurfaceSize(const Size(1000, 900));
      await tester.pumpWidget(MaterialApp(home: ListScreen(estado: estado)));
      await tester.pump();
      return estado;
    }

    /// Toca «Marcar» en la fila y confirma en el diálogo, dejando correr la red de verdad.
    Future<void> marcarConToque(WidgetTester tester, String nombre) async {
      await tester.tap(find.descendant(of: filaDe(nombre), matching: find.widgetWithText(FilledButton, 'Marcar')));
      await tester.pumpAndSettle();
      expect(find.text('Marcar como servido sin escanear el QR.'), findsOneWidget);
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Marcar')));
      await dejarCorrerLaRed(tester, () => find.byType(SnackBar).evaluate().isNotEmpty);
    }

    testWidgets('el toque en una acreditada manda /api/line/consume con el token de su reserva',
        (tester) async {
      final estado = await abrir(tester, tresReservas());
      responder = (tk) => {
            'status': 'Ok',
            'ticket': reserva('a1', 'Ana Pérez', 'Yadran', acreditada: true, tieneTicket: true, estado: 'servido'),
          };

      await marcarConToque(tester, 'Ana Pérez');

      expect(consumos, hasLength(1));
      expect(consumos.single['ticket'], 'tok-a1');
      expect(consumos.single['operator'], 'Raquel');
      expect(consumos.single.containsKey('enCaja'), isFalse);
      expect(find.text('Ana Pérez: servido'), findsOneWidget);
      expect(estado.dia!.tickets.firstWhere((t) => t.id == 'a1').estado, EstadoTicket.servido);
      expect(estado.pendientes, 0);

      estado.dispose();
      await tester.binding.setSurfaceSize(null);
    });

    testWidgets('servidor anterior: la acreditada sin marca se marca igual con el toque', (tester) async {
      final estado = await abrir(tester, [reserva('a1', 'Ana Pérez', 'Yadran', acreditada: true)]);
      responder = (_) => {'status': 'Ok', 'ticket': null};

      await marcarConToque(tester, 'Ana Pérez');

      expect(consumos.single['ticket'], 'tok-a1');
      expect(estado.dia!.tickets.single.estado, EstadoTicket.servido);
      estado.dispose();
      await tester.binding.setSurfaceSize(null);
    });

    testWidgets('el servidor responde SinTicket: no se sirve, aviso en rojo y la copia aprende',
        (tester) async {
      // Copia vieja: el servidor de la descarga no mandaba tieneTicket.
      final estado = await abrir(tester, [reserva('b2', 'Bruno Díaz', 'Yadran', acreditada: true)]);
      responder = (_) => {'status': 'SinTicket', 'ticket': null};

      await marcarConToque(tester, 'Bruno Díaz');

      expect(consumos.single['ticket'], 'tok-b2');
      final t = estado.dia!.tickets.single;
      expect(t.estado, EstadoTicket.vigente);
      expect(t.tieneTicket, isFalse);
      expect(find.textContaining('Sin ticket: Bruno Díaz'), findsOneWidget);
      // Y la fila ya lo dice.
      expect(find.descendant(of: filaDe('Bruno Díaz'), matching: find.text('sin ticket')), findsOneWidget);
      estado.dispose();
      await tester.binding.setSurfaceSize(null);
    });
  });

  group('sin señal', () {
    // El puerto 1 no lo escucha nadie: cada llamada falla como en el casino con la red caída.
    Future<AppState> iniciar(List<Map<String, dynamic>> tickets) async {
      SharedPreferences.setMockInitialValues(preferencias(tickets, baseUrl: 'http://127.0.0.1:1'));
      final estado = AppState(LocalStore());
      await estado.iniciar();
      return estado;
    }

    test('acreditada con ticket: se sirve contra la copia y se encola como cualquiera', () async {
      final estado = await iniciar(tresReservas());
      final r = await estado.marcar('tok-a1');
      expect(r.resultado, ResultadoMarca.ok);
      expect(estado.pendientes, 1);
      expect(estado.cola.single.ticket, 'tok-a1');
      expect(estado.dia!.tickets.firstWhere((t) => t.id == 'a1').estado, EstadoTicket.servido);
      estado.dispose();
    });

    test('acreditada SIN ticket: no se sirve ni se encola, responde «sin ticket»', () async {
      final estado = await iniciar(tresReservas());
      final r = await estado.marcar('tok-b2');
      expect(r.resultado, ResultadoMarca.sinTicket);
      expect(r.ticket!.persona, 'Bruno Díaz');
      expect(estado.pendientes, 0);
      expect(estado.dia!.tickets.firstWhere((t) => t.id == 'b2').estado, EstadoTicket.vigente);

      // También por su código dictado.
      final porCodigo = await estado.marcar('CB2000');
      expect(porCodigo.resultado, ResultadoMarca.sinTicket);
      expect(estado.pendientes, 0);
      estado.dispose();
    });

    test('abierta (tieneTicket null): se sirve y se encola como siempre', () async {
      final estado = await iniciar(tresReservas());
      final r = await estado.marcar('tok-c3');
      expect(r.resultado, ResultadoMarca.ok);
      expect(estado.pendientes, 1);
      estado.dispose();
    });

    test('tieneTicket false frena aunque la copia no diga acreditada (el servidor solo lo manda a quien lo necesita)',
        () async {
      final estado = await iniciar([reserva('m5', 'Marta Mixta', 'Mixta SpA', tieneTicket: false)]);
      final r = await estado.marcar('tok-m5');
      expect(r.resultado, ResultadoMarca.sinTicket);
      expect(estado.pendientes, 0);
      estado.dispose();
    });

    test('servidor anterior (tieneTicket nulo): la acreditada se sirve y se encola, como hoy', () async {
      final estado = await iniciar([reserva('a1', 'Ana Pérez', 'Yadran', acreditada: true)]);
      final r = await estado.marcar('tok-a1');
      expect(r.resultado, ResultadoMarca.ok);
      expect(estado.pendientes, 1);
      estado.dispose();
    });

    test('acreditada con tieneTicket null explícito: se sirve y se encola, como hoy', () async {
      final estado = await iniciar([
        reserva('g7', 'Gina Invitada', 'Yadran', acreditada: true, tieneTicket: null),
      ]);
      expect(estado.dia!.tickets.single.tieneTicket, isNull);
      final r = await estado.marcar('tok-g7');
      expect(r.resultado, ResultadoMarca.ok);
      expect(estado.pendientes, 1);
      expect(estado.cola.single.ticket, 'tok-g7');
      expect(estado.dia!.tickets.single.estado, EstadoTicket.servido);
      estado.dispose();
    });

    testWidgets('el toque en la lista sobre una acreditada sin ticket avisa «Sin ticket»', (tester) async {
      SharedPreferences.setMockInitialValues(
          preferencias(tresReservas(), baseUrl: 'http://127.0.0.1:1'));
      final estado = AppState(LocalStore());
      await tester.runAsync(estado.iniciar);
      await tester.binding.setSurfaceSize(const Size(1000, 900));
      await tester.pumpWidget(MaterialApp(home: ListScreen(estado: estado)));
      await tester.pump();

      await tester.tap(find.descendant(
          of: filaDe('Bruno Díaz'), matching: find.widgetWithText(FilledButton, 'Marcar')));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Marcar')));
      await dejarCorrerLaRed(tester, () => find.byType(SnackBar).evaluate().isNotEmpty);

      expect(find.textContaining('Sin ticket: Bruno Díaz'), findsOneWidget);
      expect(estado.pendientes, 0);
      expect(find.descendant(of: filaDe('Bruno Díaz'), matching: find.widgetWithText(FilledButton, 'Marcar')),
          findsOneWidget);
      estado.dispose();
      await tester.binding.setSurfaceSize(null);
    });
  });
}

const _falta = Object();
