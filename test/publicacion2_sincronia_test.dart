import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:makki_fila/src/api/models.dart';
import 'package:makki_fila/src/app_state.dart';
import 'package:makki_fila/src/data/local_store.dart';
import 'package:makki_fila/src/screens/list_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Publicación 2 (re-revisión de la v1.0.39): ValeCobrado aceptado y ValeYaUsado rechazo (N1), dos
/// sincronizar a la vez (N2), ver todos los rechazos (N3), el
/// orden de guardado (N6), sin token en disco (N7) y la copia corregida con señal (F4).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> reserva(String id, String nombre,
      {String estado = 'vigente', String opcion = 'Cazuela', String? consumida}) =>
      {
        'id': id, 'code': 'C${id.toUpperCase()}000'.substring(0, 6), 'token': 'tok-$id',
        'personName': nombre, 'area': null, 'clientName': 'Yadran', 'selfManaged': false,
        'optionName': opcion, 'state': estado, 'consumedUtc': consumida, 'comment': null,
      };

  Map<String, dynamic> diaJson(List<Map<String, dynamic>> tickets) => {
        'date': '2026-12-16',
        'unitName': 'Casino Bernardino',
        'status': 'publicada',
        'notes': null,
        'options': [
          {'id': 'o1', 'name': 'Cazuela', 'quota': 80, 'reserved': 3},
        ],
        'tickets': tickets,
      };

  final marcadoA = DateTime.utc(2026, 12, 16, 16, 5);
  // Un QR rotativo leído sin señal: para el sync es solo el texto que se encoló.
  const vale = 'MK1.ABC123.4567.890123';

  late HttpServer servidor;
  late Map<String, int> llamadas;
  late List<List<Map<String, dynamic>>> cuerposSync;
  late Map<String, dynamic> hoy;
  late FutureOr<Object?> Function(HttpRequest req, Map<String, dynamic> cuerpo) alSincronizar;
  late FutureOr<Object?> Function(HttpRequest req, Map<String, dynamic> cuerpo) alConsumir;

  setUp(() async {
    HttpOverrides.global = null;
    llamadas = {};
    cuerposSync = [];
    alSincronizar = (_, __) => {'applied': 0, 'results': []};
    alConsumir = (_, __) => 503;
    servidor = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    servidor.listen((req) async {
      final ruta = req.uri.path;
      llamadas[ruta] = (llamadas[ruta] ?? 0) + 1;
      Object? respuesta;
      try {
        final texto = await utf8.decodeStream(req);
        final cuerpo = texto.isEmpty ? <String, dynamic>{} : jsonDecode(texto) as Map<String, dynamic>;
        if (ruta == '/api/line/sync') {
          cuerposSync.add([for (final m in cuerpo['marks'] as List) Map<String, dynamic>.from(m as Map)]);
        }
        respuesta = switch (ruta) {
          '/api/line/session' => {'device': {'name': 'Tablet 1', 'unitName': 'Casino Bernardino'}},
          '/api/line/today' => hoy,
          '/api/line/claves-del-dia' => 404,
          '/api/line/sync' => await alSincronizar(req, cuerpo),
          '/api/line/consume' => await alConsumir(req, cuerpo),
          _ => 404,
        };
      } catch (_) {
        respuesta = 500;
      }
      if (respuesta == _cortar) return;
      if (respuesta is int) {
        req.response.statusCode = respuesta;
      } else {
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(respuesta));
      }
      await req.response.close();
    });
  });

  tearDown(() => servidor.close(force: true));

  void equipo(List<Map<String, dynamic>> tickets,
      {List<Map<String, dynamic>> cola = const [], List<Map<String, dynamic>>? rechazos}) {
    SharedPreferences.setMockInitialValues({
      'baseUrl': 'http://127.0.0.1:${servidor.port}',
      'deviceToken': 'mk_de_prueba',
      'operador': 'Raquel',
      'modoMeson': 'fila',
      'diaCache': jsonEncode(diaJson(tickets)),
      'colaPendiente': jsonEncode(cola),
      if (rechazos != null) 'marcasRechazadas': jsonEncode(rechazos),
    });
  }

  Map<String, dynamic> marca(String ticket, {DateTime? cuando}) => {
        'ticket': ticket, 'operator': 'Raquel', 'atUtc': (cuando ?? marcadoA).toIso8601String(),
      };

  Ticket ticketDe(AppState e, String id) => e.dia!.tickets.firstWhere((t) => t.id == id);

  Future<Map<String, dynamic>> guardado(String clave) async {
    final p = await SharedPreferences.getInstance();
    return {'v': jsonDecode(p.getString(clave) ?? 'null')};
  }

  /// Equipo que arranca con un /sync caído: la cola queda como se dejó.
  Future<AppState> arrancar() async {
    final antes = alSincronizar;
    alSincronizar = (_, __) => 500;
    final e = AppState(LocalStore());
    await e.iniciar();
    alSincronizar = antes;
    return e;
  }

  group('N1: ticket suelto con QR rotativo servido sin señal', () {
    test('ValeCobrado es un Ok: no sale en el aviso y la marca deja la cola', () async {
      hoy = diaJson([reserva('a1', 'Ana Pérez')]);
      equipo([reserva('a1', 'Ana Pérez', estado: 'servido')], cola: [marca('tok-a1'), marca(vale)]);
      final e = await arrancar();
      alSincronizar = (_, __) => {
            'applied': 2,
            'results': [
              {'ticket': 'tok-a1', 'status': 'Ok', 'persona': 'Ana Pérez', 'opcion': 'Cazuela'},
              {'ticket': vale, 'status': 'ValeCobrado', 'persona': 'Valeria Soto', 'opcion': null},
            ],
          };
      final r = await e.sincronizar(refrescarDespues: false);
      expect(r.aplicadas, 2);
      expect(r.rechazadas, 0);
      expect(e.rechazos, isEmpty);
      expect(e.pendientes, 0);
      e.dispose();
    });

    test('ValeYaUsado sigue siendo un rechazo, como en la v1.0.39', () async {
      hoy = diaJson([]);
      equipo([], cola: [marca(vale)]);
      final e = await arrancar();
      alSincronizar = (_, __) => {
            'applied': 1,
            'results': [{'ticket': vale, 'status': 'ValeYaUsado', 'persona': 'Valeria Soto', 'opcion': null}],
          };
      final r = await e.sincronizar(refrescarDespues: false);
      expect(r.rechazadas, 1);
      expect(e.pendientes, 0);
      final x = e.rechazos.single;
      expect(x.motivo, 'Ese vale ya se había usado');
      expect(x.persona, 'Valeria Soto');
      expect(x.cuandoUtc, marcadoA);
      e.dispose();
    });
  });

  group('N2: dos sincronizar a la vez', () {
    test('el segundo no manda nada, espera al primero, y el rechazo sale una sola vez', () async {
      hoy = diaJson([reserva('b2', 'Bruno Díaz')]);
      equipo([reserva('b2', 'Bruno Díaz', estado: 'servido')], cola: [marca('tok-b2')]);
      final e = await arrancar();
      final antes = llamadas['/api/line/sync'] ?? 0;

      final soltar = Completer<void>();
      alSincronizar = (_, __) async {
        await soltar.future;
        return {
          'applied': 1,
          'results': [{'ticket': 'tok-b2', 'status': 'SinTicket', 'persona': 'Bruno Díaz', 'opcion': 'Cazuela'}],
        };
      };
      final temporizador = e.sincronizar(silencioso: true);
      while ((llamadas['/api/line/sync'] ?? 0) < antes + 1) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final boton = e.sincronizar();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      soltar.complete();
      final r1 = await temporizador;
      final r2 = await boton;

      expect(llamadas['/api/line/sync'], antes + 1, reason: 'un solo envío');
      expect(e.rechazos, hasLength(1));
      expect(r1.rechazadas, 1);
      expect(r2.rechazadas, 1, reason: 'el botón recibe lo que contestó el envío en curso');

      // Terminado, se puede volver a sincronizar.
      expect(e.pendientes, 0);
      e.dispose();
    });
  });

  group('N6: el aviso no se pierde si la app muere al guardar', () {
    test('muere después de guardar los rechazos y antes de sacar la marca: al volver, el aviso está y no se duplica',
        () async {
      hoy = diaJson([reserva('b2', 'Bruno Díaz')]);
      equipo([reserva('b2', 'Bruno Díaz', estado: 'servido')], cola: [marca('tok-b2')]);
      final store = _StoreQueMuere();
      alSincronizar = (_, __) => 500;
      final e = AppState(store);
      await e.iniciar();

      alSincronizar = (_, __) {
        store.morirAlGuardarCola = true; // la respuesta ya está: lo que siga es después del envío
        return {
          'applied': 1,
          'results': [{'ticket': 'tok-b2', 'status': 'SinTicket', 'persona': 'Bruno Díaz', 'opcion': 'Cazuela'}],
        };
      };
      await expectLater(e.sincronizar(refrescarDespues: false), throwsA(isA<_Muerte>()));
      e.dispose();

      // En el disco: el aviso ya estaba y la marca sigue en la cola.
      expect((await guardado('marcasRechazadas'))['v'], hasLength(1));
      expect((await guardado('colaPendiente'))['v'], hasLength(1));

      // Se abre de nuevo: reenvía, el servidor rechaza lo mismo y el aviso sigue siendo uno.
      final otra = AppState(LocalStore());
      await otra.iniciar();
      expect(otra.pendientes, 0);
      expect(otra.rechazos, hasLength(1));
      expect(otra.rechazos.single.persona, 'Bruno Díaz');
      otra.dispose();
    });
  });

  group('N7: los rechazos guardados no llevan el token', () {
    test('en disco: nombre, opción, motivo y hora, sin la lectura; lo guardado por la versión anterior se lee igual',
        () async {
      hoy = diaJson([reserva('b2', 'Bruno Díaz')]);
      equipo([reserva('b2', 'Bruno Díaz', estado: 'servido')], cola: [marca('tok-b2')], rechazos: [
        {'ticket': 'tok-viejo', 'persona': 'Ana Pérez', 'opcion': 'Cazuela', 'motivo': 'Ticket vencido',
          'atUtc': marcadoA.toIso8601String()},
      ]);
      final e = await arrancar();
      expect(e.rechazos.single.persona, 'Ana Pérez');

      alSincronizar = (_, __) => {
            'applied': 1,
            'results': [{'ticket': 'tok-b2', 'status': 'SinTicket', 'persona': 'Bruno Díaz', 'opcion': 'Cazuela'}],
          };
      await e.sincronizar(refrescarDespues: false);
      final enDisco = (await SharedPreferences.getInstance()).getString('marcasRechazadas')!;
      expect(enDisco, isNot(contains('tok-')));
      expect(enDisco, isNot(contains('"ticket"')));
      expect((jsonDecode(enDisco) as List).map((x) => (x as Map)['persona']), ['Ana Pérez', 'Bruno Díaz']);
      e.dispose();
    });
  });

  group('F4: con señal, «ya servida» y «anulada» corrigen la copia', () {
    test('AlreadyConsumed con la reserva del servidor: servida con su hora', () async {
      final servidaA = DateTime.utc(2026, 12, 16, 15, 40);
      hoy = diaJson([reserva('a1', 'Ana Pérez')]);
      equipo([reserva('a1', 'Ana Pérez')]);
      final e = AppState(LocalStore());
      await e.iniciar();
      alConsumir = (_, __) => {
            'status': 'AlreadyConsumed',
            'ticket': reserva('a1', 'Ana Pérez', estado: 'servido', consumida: servidaA.toIso8601String()),
          };
      expect((await e.marcar('tok-a1')).resultado, ResultadoMarca.yaConsumido);
      expect(ticketDe(e, 'a1').estado, EstadoTicket.servido);
      expect(ticketDe(e, 'a1').consumidoUtc, servidaA);

      // Y si se cae la red, la tablet no la sirve otra vez.
      alConsumir = (_, __) => 503;
      expect((await e.marcar('tok-a1')).resultado, ResultadoMarca.yaConsumido);
      expect(e.pendientes, 0);
      e.dispose();

      // Quedó guardado en la copia del equipo.
      final copia = (await guardado('diaCache'))['v'] as Map<String, dynamic>;
      expect(((copia['tickets'] as List).single as Map)['state'], 'servido');
    });

    test('AlreadyConsumed sin la reserva del servidor: la de la copia queda servida', () async {
      hoy = diaJson([reserva('a1', 'Ana Pérez')]);
      equipo([reserva('a1', 'Ana Pérez')]);
      final e = AppState(LocalStore());
      await e.iniciar();
      alConsumir = (_, __) => {'status': 'AlreadyConsumed', 'ticket': null};
      await e.marcar('tok-a1');
      expect(ticketDe(e, 'a1').estado, EstadoTicket.servido);
      expect(ticketDe(e, 'a1').consumidoUtc, isNotNull);
      e.dispose();
    });

    test('Cancelled con la reserva: anulada; sin la reserva (un ticket suelto anulado): la copia no se toca',
        () async {
      hoy = diaJson([reserva('a1', 'Ana Pérez'), reserva('b2', 'Bruno Díaz')]);
      equipo([reserva('a1', 'Ana Pérez'), reserva('b2', 'Bruno Díaz')]);
      final e = AppState(LocalStore());
      await e.iniciar();
      alConsumir = (_, __) => {'status': 'Cancelled', 'ticket': reserva('a1', 'Ana Pérez', estado: 'anulado')};
      expect((await e.marcar('tok-a1')).resultado, ResultadoMarca.anulado);
      expect(ticketDe(e, 'a1').estado, EstadoTicket.anulado);

      alConsumir = (_, __) => {'status': 'Cancelled', 'ticket': null};
      expect((await e.marcar('tok-b2')).resultado, ResultadoMarca.anulado);
      expect(ticketDe(e, 'b2').estado, EstadoTicket.vigente);
      e.dispose();
    });
  });

  group('N3: el aviso deja ver todos antes de cerrarlos', () {
    testWidgets('con 9 rechazos: muestra 6 y «y 3 más»; «Ver todos» despliega los 9; «Entendido» cierra',
        (tester) async {
      final nombres = [for (var i = 1; i <= 9; i++) 'Persona $i'];
      hoy = diaJson([]);
      equipo([], rechazos: [
        for (final (i, n) in nombres.indexed)
          {'persona': n, 'opcion': 'Cazuela', 'motivo': 'Sin ticket: su empresa no se lo entrega',
            'atUtc': marcadoA.add(Duration(minutes: i)).toIso8601String()},
      ]);
      final estado = AppState(LocalStore());
      await tester.runAsync(estado.iniciar);
      await tester.binding.setSurfaceSize(const Size(1100, 900));
      await tester.pumpWidget(MaterialApp(home: ListScreen(estado: estado)));
      await tester.pump();

      final aviso = find.byKey(const ValueKey('aviso.rechazos'));
      Finder linea(String n) => find.descendant(of: aviso, matching: find.textContaining('$n ·'));
      expect(linea('Persona 6'), findsOneWidget);
      expect(linea('Persona 7'), findsNothing);
      expect(find.descendant(of: aviso, matching: find.text('y 3 más')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('aviso.rechazos.ver-todos')));
      await tester.pump();
      for (final n in nombres) {
        expect(linea(n), findsOneWidget, reason: n);
      }
      expect(find.descendant(of: aviso, matching: find.text('y 3 más')), findsNothing);
      expect(find.text('Ver menos'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('aviso.rechazos.ver-todos')));
      await tester.pump();
      expect(linea('Persona 9'), findsNothing);

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('aviso.rechazos.cerrar')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(aviso, findsNothing);
      expect(estado.rechazos, isEmpty);
      estado.dispose();
      await tester.binding.setSurfaceSize(null);
    });

    testWidgets('con 6 o menos no hay «Ver todos»', (tester) async {
      hoy = diaJson([]);
      equipo([], rechazos: [
        {'persona': 'Valeria Soto', 'motivo': 'Ese vale ya se había usado', 'atUtc': marcadoA.toIso8601String()},
      ]);
      final estado = AppState(LocalStore());
      await tester.runAsync(estado.iniciar);
      await tester.binding.setSurfaceSize(const Size(1100, 900));
      await tester.pumpWidget(MaterialApp(home: ListScreen(estado: estado)));
      await tester.pump();
      expect(find.byKey(const ValueKey('aviso.rechazos')), findsOneWidget);
      expect(find.byKey(const ValueKey('aviso.rechazos.ver-todos')), findsNothing);
      expect(find.textContaining('No quedó registrada como servida'), findsOneWidget);
      estado.dispose();
      await tester.binding.setSurfaceSize(null);
    });
  });
}

class _Muerte implements Exception {}

/// Un equipo que «se apaga» en el primer guardado de la cola después de que el servidor contestó.
class _StoreQueMuere extends LocalStore {
  bool morirAlGuardarCola = false;

  @override
  Future<void> guardarCola(List<MarcaPendiente> marcas) {
    if (morirAlGuardarCola) throw _Muerte();
    return super.guardarCola(marcas);
  }
}

const _cortar = Object();
