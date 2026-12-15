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

/// Revisión del 15-12-2026: lo que el servidor rechaza al sincronizar no se pierde en silencio,
/// la copia se corrige con lo que dijo, y las carreras entre un refresco y un toque.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> reserva(String id, String nombre, String empresa,
      {bool acreditada = true, Object? tieneTicket = _falta, String estado = 'vigente', String opcion = 'Cazuela'}) {
    final j = <String, dynamic>{
      'id': id, 'code': 'C${id.toUpperCase()}000'.substring(0, 6), 'token': 'tok-$id',
      'personName': nombre, 'area': null, 'clientName': empresa, 'selfManaged': acreditada,
      'optionName': opcion, 'state': estado, 'consumedUtc': null, 'comment': null,
    };
    if (tieneTicket != _falta) j['tieneTicket'] = tieneTicket;
    return j;
  }

  Map<String, dynamic> diaJson(List<Map<String, dynamic>> tickets) => {
        'date': '2026-12-15',
        'unitName': 'Casino Bernardino',
        'status': 'publicada',
        'notes': null,
        'options': [
          {'id': 'o1', 'name': 'Cazuela', 'quota': 80, 'reserved': 3},
          {'id': 'o2', 'name': 'Pescado', 'quota': 40, 'reserved': 1},
        ],
        'tickets': tickets,
      };

  final marcadoA = DateTime.utc(2026, 12, 15, 16, 5);

  late HttpServer servidor;
  late Map<String, int> llamadas;
  // Lo que contesta el servidor de mentira; cada prueba lo ajusta.
  late Map<String, dynamic> hoy;
  late FutureOr<Object?> Function(HttpRequest req, Map<String, dynamic> cuerpo) alSincronizar;
  late FutureOr<Object?> Function(HttpRequest req, Map<String, dynamic> cuerpo) alConsumir;

  setUp(() async {
    HttpOverrides.global = null;
    llamadas = {};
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
      if (respuesta == _cortar) return; // la prueba ya cortó la conexión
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

  /// Equipo con la copia guardada y, si se pide, marcas en la cola (ya aplicadas a la copia,
  /// como las deja marcar sin señal).
  void equipo(List<Map<String, dynamic>> tickets, {List<String> cola = const [], List<Map<String, dynamic>>? rechazos}) {
    final copia = [
      for (final t in tickets)
        cola.contains(t['token']) ? {...t, 'state': 'servido', 'consumedUtc': marcadoA.toIso8601String()} : t,
    ];
    SharedPreferences.setMockInitialValues({
      'baseUrl': 'http://127.0.0.1:${servidor.port}',
      'deviceToken': 'mk_de_prueba',
      'operador': 'Raquel',
      'modoMeson': 'fila',
      'diaCache': jsonEncode(diaJson(copia)),
      'colaPendiente': jsonEncode([
        for (final c in cola) {'ticket': c, 'operator': 'Raquel', 'atUtc': marcadoA.toIso8601String()},
      ]),
      if (rechazos != null) 'marcasRechazadas': jsonEncode(rechazos),
    });
  }

  Ticket ticketDe(AppState e, String id) => e.dia!.tickets.firstWhere((t) => t.id == id);

  group('rechazos al sincronizar', () {
    test('500 al sincronizar: la cola queda entera; después entra y los rechazos se ven con nombre y motivo',
        () async {
      // Copia vieja (sin tieneTicket) y servidor viejo en /today: nada se filtra al refrescar.
      final tickets = [reserva('a1', 'Ana Pérez', 'Yadran'), reserva('b2', 'Bruno Díaz', 'Yadran', opcion: 'Pescado')];
      hoy = diaJson(tickets);
      equipo(tickets, cola: ['tok-a1', 'tok-b2']);
      alSincronizar = (_, __) => 500;

      final estado = AppState(LocalStore());
      await estado.iniciar();
      expect(estado.pendientes, 2, reason: 'un 500 no vacía la cola');
      expect(estado.rechazos, isEmpty);

      // Vuelve el servidor: una entra y la otra es SinTicket.
      alSincronizar = (_, __) => {
            'applied': 2,
            'results': [
              {'ticket': 'tok-a1', 'status': 'Ok', 'persona': 'Ana Pérez', 'opcion': 'Cazuela'},
              {'ticket': 'tok-b2', 'status': 'SinTicket', 'persona': 'Bruno Díaz', 'opcion': 'Pescado'},
            ],
          };
      // El /today de después ya sabe que Bruno no tiene ticket.
      hoy = diaJson([
        reserva('a1', 'Ana Pérez', 'Yadran', tieneTicket: true, estado: 'servido'),
        reserva('b2', 'Bruno Díaz', 'Yadran', tieneTicket: false, opcion: 'Pescado'),
      ]);
      final antes = llamadas['/api/line/today'] ?? 0;
      // Así lo llama el reintento de fondo: silencioso.
      final r = await estado.sincronizar(silencioso: true);

      expect(r.aplicadas, 1);
      expect(r.rechazadas, 1);
      expect(estado.pendientes, 0);
      expect(estado.rechazos, hasLength(1));
      final rechazo = estado.rechazos.single;
      expect(rechazo.persona, 'Bruno Díaz');
      expect(rechazo.opcion, 'Pescado');
      expect(rechazo.motivo, startsWith('Sin ticket'));
      expect(rechazo.cuandoUtc, marcadoA);

      // Se refrescó el día después de sincronizar, y la copia quedó como el servidor.
      expect(llamadas['/api/line/today'], greaterThan(antes));
      expect(ticketDe(estado, 'a1').estado, EstadoTicket.servido);
      expect(ticketDe(estado, 'b2').estado, EstadoTicket.vigente);
      expect(ticketDe(estado, 'b2').tieneTicket, isFalse);
      estado.dispose();

      // El aviso sobrevive a que se cierre la app, hasta que alguien lo cierre.
      final otra = AppState(LocalStore());
      await otra.iniciar();
      expect(otra.rechazos.single.persona, 'Bruno Díaz');
      await otra.descartarRechazos();
      expect(otra.rechazos, isEmpty);
      otra.dispose();
      final tercera = AppState(LocalStore());
      await tercera.iniciar();
      expect(tercera.rechazos, isEmpty);
      tercera.dispose();
    });

    test('la copia se corrige aunque no se refresque: SinTicket → sin ticket y pendiente; Cancelled → anulada',
        () async {
      final tickets = [
        reserva('a1', 'Ana Pérez', 'Yadran'),
        reserva('b2', 'Bruno Díaz', 'Yadran'),
        reserva('c3', 'Carla Soto', 'Sealand', acreditada: false),
      ];
      hoy = diaJson(tickets);
      equipo(tickets, cola: ['tok-a1', 'tok-b2', 'tok-c3']);
      alSincronizar = (_, __) => 500;
      final estado = AppState(LocalStore());
      await estado.iniciar();
      expect(estado.pendientes, 3);

      alSincronizar = (_, __) => {
            'applied': 3,
            'results': [
              {'ticket': 'tok-a1', 'status': 'AlreadyConsumed', 'persona': 'Ana Pérez', 'opcion': 'Cazuela'},
              {'ticket': 'tok-b2', 'status': 'SinTicket', 'persona': null, 'opcion': null},
              {'ticket': 'tok-c3', 'status': 'Cancelled', 'persona': 'Carla Soto', 'opcion': 'Cazuela'},
            ],
          };
      final r = await estado.sincronizar(refrescarDespues: false);
      expect(r.rechazadas, 2);
      expect(ticketDe(estado, 'a1').estado, EstadoTicket.servido, reason: 'ya servida cuenta como servida');
      expect(ticketDe(estado, 'b2').estado, EstadoTicket.vigente);
      expect(ticketDe(estado, 'b2').tieneTicket, isFalse);
      expect(ticketDe(estado, 'c3').estado, EstadoTicket.anulado);
      // Sin nombre del servidor, sale el de la copia.
      expect(estado.rechazos.map((x) => x.persona), ['Bruno Díaz', 'Carla Soto']);
      expect(estado.rechazos.last.motivo, 'La reserva estaba anulada');
      estado.dispose();
    });

    test('conexión cortada al sincronizar (como un tiempo agotado): la cola no se pierde', () async {
      final tickets = [reserva('a1', 'Ana Pérez', 'Yadran')];
      hoy = diaJson(tickets);
      equipo(tickets, cola: ['tok-a1']);
      alSincronizar = (req, _) async {
        final s = await req.response.detachSocket();
        s.destroy();
        return _cortar;
      };
      final estado = AppState(LocalStore());
      await estado.iniciar();
      final r = await estado.sincronizar();
      expect(r.aplicadas, 0);
      expect(r.rechazadas, 0);
      expect(estado.pendientes, 1);
      expect(estado.rechazos, isEmpty);
      estado.dispose();
    });

    test('lo que se marca mientras se espera la respuesta del sync no se pierde', () async {
      final tickets = [reserva('a1', 'Ana Pérez', 'Yadran'), reserva('d4', 'Diego Ruiz', 'Yadran')];
      hoy = diaJson(tickets);
      equipo(tickets, cola: ['tok-a1']);
      alSincronizar = (_, __) => 500;
      final estado = AppState(LocalStore());
      await estado.iniciar();

      final soltar = Completer<void>();
      alSincronizar = (_, __) async {
        await soltar.future;
        return {
          'applied': 1,
          'results': [{'ticket': 'tok-a1', 'status': 'Ok', 'persona': 'Ana Pérez', 'opcion': 'Cazuela'}],
        };
      };
      final enviando = estado.sincronizar(refrescarDespues: false);
      while ((llamadas['/api/line/sync'] ?? 0) < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      // /consume contesta 503: se marca sin señal y se encola mientras el sync sigue en vuelo.
      expect((await estado.marcar('tok-d4')).resultado, ResultadoMarca.ok);
      expect(estado.pendientes, 2);
      soltar.complete();
      await enviando;

      expect(estado.pendientes, 1);
      expect(estado.cola.single.ticket, 'tok-d4');
      estado.dispose();
    });

    test('refrescar con cola: se reaplica lo encolado; lo «sin ticket» no se da por servido pero viaja en el sync',
        () async {
      final tickets = [reserva('a1', 'Ana Pérez', 'Yadran'), reserva('b2', 'Bruno Díaz', 'Yadran')];
      hoy = diaJson([
        reserva('a1', 'Ana Pérez', 'Yadran', tieneTicket: true),
        reserva('b2', 'Bruno Díaz', 'Yadran', tieneTicket: false),
      ]);
      equipo(tickets, cola: ['tok-a1', 'tok-b2']);
      alSincronizar = (_, __) => 500; // el sync falla, el /today sí responde

      final estado = AppState(LocalStore());
      await estado.iniciar();

      // Las dos siguen en la cola; solo la que tiene ticket se da por servida en la copia.
      expect(estado.cola.map((m) => m.ticket), ['tok-a1', 'tok-b2']);
      expect(ticketDe(estado, 'a1').estado, EstadoTicket.servido, reason: 'lo encolado se reaplica');
      expect(ticketDe(estado, 'b2').estado, EstadoTicket.vigente);
      expect(estado.rechazos, isEmpty, reason: 'el rechazo lo decide el servidor');

      // En el próximo sync viajan las dos; el servidor rechaza a Bruno y el aviso sale por results.
      late List<String> enviadas;
      alSincronizar = (_, cuerpo) {
        enviadas = [for (final m in cuerpo['marks'] as List) (m as Map)['ticket'] as String];
        return {
          'applied': 2,
          'results': [
            {'ticket': 'tok-a1', 'status': 'Ok', 'persona': 'Ana Pérez', 'opcion': 'Cazuela'},
            {'ticket': 'tok-b2', 'status': 'SinTicket', 'persona': 'Bruno Díaz', 'opcion': 'Cazuela'},
          ],
        };
      };
      await estado.sincronizar();
      expect(enviadas, ['tok-a1', 'tok-b2']);
      expect(estado.pendientes, 0);
      expect(estado.rechazos.single.persona, 'Bruno Díaz');
      expect(estado.rechazos.single.motivo, startsWith('Sin ticket'));
      expect(ticketDe(estado, 'b2').estado, EstadoTicket.vigente);
      estado.dispose();
    });

    test('refrescar con cola: si entretanto le entregaron el ticket, el servidor la sirve', () async {
      final tickets = [reserva('b2', 'Bruno Díaz', 'Yadran')];
      hoy = diaJson([reserva('b2', 'Bruno Díaz', 'Yadran', tieneTicket: false)]);
      equipo(tickets, cola: ['tok-b2']);
      alSincronizar = (_, __) => 500;
      final estado = AppState(LocalStore());
      await estado.iniciar();
      expect(estado.pendientes, 1);

      alSincronizar = (_, __) => {
            'applied': 1,
            'results': [{'ticket': 'tok-b2', 'status': 'Ok', 'persona': 'Bruno Díaz', 'opcion': 'Cazuela'}],
          };
      hoy = diaJson([reserva('b2', 'Bruno Díaz', 'Yadran', tieneTicket: true, estado: 'servido')]);
      await estado.sincronizar();
      expect(estado.pendientes, 0);
      expect(estado.rechazos, isEmpty);
      expect(ticketDe(estado, 'b2').estado, EstadoTicket.servido);
      estado.dispose();
    });
  });

  group('carrera entre refresco y toque', () {
    test('con señal: el Ok se aplica a la copia nueva, no al objeto de antes del refresco', () async {
      hoy = diaJson([reserva('a1', 'Ana Pérez', 'Yadran', tieneTicket: true)]);
      equipo([reserva('a1', 'Ana Pérez', 'Yadran', tieneTicket: true)]);
      final estado = AppState(LocalStore());
      await estado.iniciar();
      final antes = ticketDe(estado, 'a1');

      final soltar = Completer<void>();
      alConsumir = (_, __) async {
        await soltar.future;
        return {'status': 'Ok', 'ticket': null};
      };
      final marcando = estado.marcar('tok-a1');
      while ((llamadas['/api/line/consume'] ?? 0) < 1) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await estado.refrescar();
      expect(identical(ticketDe(estado, 'a1'), antes), isFalse, reason: 'el refresco trajo objetos nuevos');
      soltar.complete();
      expect((await marcando).resultado, ResultadoMarca.ok);
      expect(ticketDe(estado, 'a1').estado, EstadoTicket.servido);
      estado.dispose();
    });

    test('sin señal: si el refresco trajo «sin ticket» mientras se esperaba, no se sirve ni se encola', () async {
      hoy = diaJson([reserva('b2', 'Bruno Díaz', 'Yadran')]);
      equipo([reserva('b2', 'Bruno Díaz', 'Yadran')]);
      final estado = AppState(LocalStore());
      await estado.iniciar();

      final soltar = Completer<void>();
      alConsumir = (_, __) async {
        await soltar.future;
        return 503; // se cae la red para el consume
      };
      final marcando = estado.marcar('tok-b2');
      while ((llamadas['/api/line/consume'] ?? 0) < 1) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      hoy = diaJson([reserva('b2', 'Bruno Díaz', 'Yadran', tieneTicket: false)]);
      await estado.refrescar();
      soltar.complete();

      expect((await marcando).resultado, ResultadoMarca.sinTicket);
      expect(estado.pendientes, 0);
      expect(ticketDe(estado, 'b2').estado, EstadoTicket.vigente);
      estado.dispose();
    });
  });

  group('SinTicket con señal corrige la copia sin depender de «acreditada»', () {
    test('con la reserva del servidor: se reemplaza en la copia', () async {
      // La copia dice que su empresa es abierta (atrasada); el servidor manda la reserva al día.
      hoy = diaJson([reserva('b2', 'Bruno Díaz', 'Yadran', acreditada: false)]);
      equipo([reserva('b2', 'Bruno Díaz', 'Yadran', acreditada: false)]);
      final estado = AppState(LocalStore());
      await estado.iniciar();

      alConsumir = (_, __) => {
            'status': 'SinTicket',
            'ticket': reserva('b2', 'Bruno Díaz', 'Yadran', acreditada: true, tieneTicket: false),
          };
      expect((await estado.marcar('tok-b2')).resultado, ResultadoMarca.sinTicket);
      final t = ticketDe(estado, 'b2');
      expect(t.acreditada, isTrue);
      expect(t.tieneTicket, isFalse);
      expect(t.estado, EstadoTicket.vigente);

      // Y si después se cae la red, tampoco se sirve.
      alConsumir = (_, __) => 503;
      expect((await estado.marcar('tok-b2')).resultado, ResultadoMarca.sinTicket);
      expect(estado.pendientes, 0);
      estado.dispose();
    });

    test('sin la reserva del servidor: se marca la copia igual', () async {
      hoy = diaJson([reserva('b2', 'Bruno Díaz', 'Yadran', acreditada: false)]);
      equipo([reserva('b2', 'Bruno Díaz', 'Yadran', acreditada: false)]);
      final estado = AppState(LocalStore());
      await estado.iniciar();

      alConsumir = (_, __) => {'status': 'SinTicket', 'ticket': null};
      expect((await estado.marcar('tok-b2')).resultado, ResultadoMarca.sinTicket);
      expect(ticketDe(estado, 'b2').tieneTicket, isFalse);

      alConsumir = (_, __) => 503;
      expect((await estado.marcar('tok-b2')).resultado, ResultadoMarca.sinTicket);
      expect(estado.pendientes, 0);
      estado.dispose();
    });
  });

  group('en pantalla', () {
    Finder filaDe(String nombre) => find.ancestor(of: find.text(nombre), matching: find.byType(ListTile));

    Future<AppState> abrirLista(WidgetTester tester) async {
      final estado = AppState(LocalStore());
      await tester.runAsync(estado.iniciar);
      await tester.binding.setSurfaceSize(const Size(1100, 900));
      await tester.pumpWidget(MaterialApp(home: ListScreen(estado: estado)));
      await tester.pump();
      return estado;
    }

    testWidgets('el aviso de rechazos aparece solo tras el reintento de fondo y queda hasta «Entendido»',
        (tester) async {
      final tickets = [reserva('b2', 'Bruno Díaz', 'Yadran', opcion: 'Pescado')];
      hoy = diaJson(tickets);
      equipo(tickets, cola: ['tok-b2']);
      alSincronizar = (_, __) => 500;
      final estado = await abrirLista(tester);
      expect(find.byKey(const ValueKey('aviso.rechazos')), findsNothing);

      alSincronizar = (_, __) => {
            'applied': 1,
            'results': [{'ticket': 'tok-b2', 'status': 'SinTicket', 'persona': 'Bruno Díaz', 'opcion': 'Pescado'}],
          };
      // Lo que hace el temporizador cada minuto: nadie tocó nada.
      await tester.runAsync(() => estado.sincronizar(silencioso: true));
      await tester.pump();

      final aviso = find.byKey(const ValueKey('aviso.rechazos'));
      expect(aviso, findsOneWidget);
      expect(find.descendant(of: aviso, matching: find.textContaining('No quedó registrada como servida')),
          findsOneWidget);
      expect(find.descendant(of: aviso, matching: find.textContaining('Bruno Díaz · Pescado — Sin ticket')),
          findsOneWidget);

      // Sigue ahí después de un rato y de otras cosas.
      await tester.pump(const Duration(minutes: 1));
      expect(aviso, findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('aviso.rechazos.cerrar')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(find.byKey(const ValueKey('aviso.rechazos')), findsNothing);
      expect(estado.rechazos, isEmpty);
      estado.dispose();
      await tester.binding.setSurfaceSize(null);
    });

    testWidgets('el diálogo de Marcar avisa cuando la fila dice «sin ticket»', (tester) async {
      final tickets = [
        reserva('a1', 'Ana Pérez', 'Yadran', tieneTicket: true),
        reserva('b2', 'Bruno Díaz', 'Yadran', tieneTicket: false),
      ];
      hoy = diaJson(tickets);
      equipo(tickets);
      final estado = await abrirLista(tester);

      await tester.tap(find.descendant(of: filaDe('Bruno Díaz'), matching: find.widgetWithText(FilledButton, 'Marcar')));
      await tester.pumpAndSettle();
      expect(find.textContaining('SIN TICKET'), findsOneWidget);
      expect(find.textContaining('no lo va a dar por servido'), findsOneWidget);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();

      await tester.tap(find.descendant(of: filaDe('Ana Pérez'), matching: find.widgetWithText(FilledButton, 'Marcar')));
      await tester.pumpAndSettle();
      expect(find.text('Marcar como servido sin escanear el QR.'), findsOneWidget);
      expect(find.textContaining('SIN TICKET'), findsNothing);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      estado.dispose();
      await tester.binding.setSurfaceSize(null);
    });
  });
}

const _falta = Object();
const _cortar = Object();
