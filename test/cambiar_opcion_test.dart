import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:makki_fila/src/api/models.dart';
import 'package:makki_fila/src/app_state.dart';
import 'package:makki_fila/src/data/local_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Cambiar la opción de una reserva desde el mesón (#22, 01-12-2026).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> ticketJson({String opcion = 'Cazuela', String estado = 'vigente'}) => {
        'id': 't1', 'code': 'ABC123', 'token': 'tok-ana', 'personName': 'Ana Pérez',
        'area': null, 'clientName': 'Yadran', 'selfManaged': false,
        'optionName': opcion, 'state': estado, 'consumedUtc': null, 'comment': null,
      };

  Map<String, dynamic> diaJson() => {
        'date': '2026-12-01',
        'unitName': 'Casino Bernardino',
        'status': 'publicada',
        'notes': null,
        'options': [
          {'id': 'o1', 'name': 'Cazuela', 'quota': 80, 'reserved': 12},
          {'id': 'o2', 'name': 'Pescado', 'quota': 20, 'reserved': 20},
          {'id': 'o3', 'name': 'Vegetariano', 'quota': 10, 'reserved': 3},
        ],
        'tickets': [
          ticketJson(),
          {
            'id': 't2', 'code': 'DEF456', 'token': 'tok-luis', 'personName': 'Luis Soto',
            'area': null, 'clientName': 'Sealand', 'selfManaged': false,
            'optionName': 'Cazuela', 'state': 'vigente', 'consumedUtc': null, 'comment': null,
          },
        ],
      };

  Map<String, dynamic> respuestaOk() => {
        'status': 'Ok',
        'sobrecupo': false,
        'opcion': {'id': 'o3', 'nombre': 'Vegetariano'},
        'ticket': ticketJson(opcion: 'Vegetariano'),
        'opciones': [
          {'id': 'o1', 'name': 'Cazuela', 'quota': 80, 'reserved': 11},
          {'id': 'o3', 'name': 'Vegetariano', 'quota': 10, 'reserved': 4},
        ],
      };

  group('parseo de la respuesta', () {
    test('Ok trae el ticket nuevo y las dos opciones', () {
      final r = RespuestaCambiar.desdeJson(respuestaOk());
      expect(r.resultado, ResultadoCambiar.ok);
      expect(r.sobrecupo, isFalse);
      expect(r.opcionNueva, 'Vegetariano');
      expect(r.ticket!.opcion, 'Vegetariano');
      expect(r.ticket!.id, 't1');
      expect(r.opciones.map((o) => (o.id, o.cupo, o.tomados)),
          [('o1', 80, 11), ('o3', 10, 4)]);
    });

    test('SinCupo dice si se puede en sobrecupo', () {
      final con = RespuestaCambiar.desdeJson(
          {'status': 'SinCupo', 'mensaje': 'No quedan.', 'sobrecupoPosible': true});
      expect(con.resultado, ResultadoCambiar.sinCupo);
      expect(con.sobrecupoPosible, isTrue);
      expect(con.mensaje, 'No quedan.');

      final sin = RespuestaCambiar.desdeJson(
          {'status': 'SinCupo', 'mensaje': 'Cupo de Bsale.', 'sobrecupoPosible': false});
      expect(sin.sobrecupoPosible, isFalse);
      expect(sin.ticket, isNull);
    });

    test('cada estado de error se reconoce y trae el mensaje del servidor', () {
      const casos = {
        'NotFound': ResultadoCambiar.noEncontrada,
        'Cancelled': ResultadoCambiar.yaAnulada,
        'AlreadyConsumed': ResultadoCambiar.yaServida,
        'Cobrada': ResultadoCambiar.cobrada,
        'MenuClosed': ResultadoCambiar.diaCerrado,
        'OtraMinuta': ResultadoCambiar.otraMinuta,
        'MismaOpcion': ResultadoCambiar.mismaOpcion,
        'AlgoNuevo': ResultadoCambiar.error,
      };
      casos.forEach((estado, esperado) {
        final r = RespuestaCambiar.desdeJson(
            {'status': estado, 'mensaje': 'm-$estado', 'sobrecupoPosible': false});
        expect(r.resultado, esperado, reason: estado);
        expect(r.mensaje, 'm-$estado');
      });
    });
  });

  test('«quedan» no baja de cero', () {
    expect(quedanDe(const OpcionMenu(id: 'a', nombre: 'A', cupo: 10, tomados: 3)), 7);
    expect(quedanDe(const OpcionMenu(id: 'a', nombre: 'A', cupo: 10, tomados: 10)), 0);
    expect(quedanDe(const OpcionMenu(id: 'a', nombre: 'A', cupo: 10, tomados: 13)), 0);
  });

  test('aplicar el cambio reemplaza el ticket y corrige las dos opciones', () {
    final dia = DiaDeTrabajo.desdeJson(diaJson());
    final r = RespuestaCambiar.desdeJson(respuestaOk());
    dia.aplicarCambio(r.ticket!, r.opciones);

    expect(dia.tickets, hasLength(2));
    expect(dia.tickets.first.id, 't1', reason: 'no salta de posición en la lista');
    expect(dia.tickets.first.opcion, 'Vegetariano');
    expect(dia.tickets[1].opcion, 'Cazuela', reason: 'los demás no se tocan');
    expect(dia.opciones.map((o) => (o.id, o.nombre, o.cupo, o.tomados)), [
      ('o1', 'Cazuela', 80, 11),
      ('o2', 'Pescado', 20, 20),
      ('o3', 'Vegetariano', 10, 4),
    ]);
  });

  group('contra el servidor', () {
    late HttpServer servidor;
    late List<Map<String, dynamic>> pedidos;
    late List<Map<String, dynamic>> respuestas;

    setUp(() async {
      // El binding de pruebas tapa el HTTP real; acá hace falta para hablar con el servidor
      // de mentira.
      HttpOverrides.global = null;
      pedidos = [];
      respuestas = [];
      servidor = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      servidor.listen((req) async {
        if (req.uri.path == '/api/line/cambiar') {
          final cuerpo = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
          pedidos.add({...cuerpo, 'device': req.headers.value('X-Makki-Device')});
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(respuestas.removeAt(0)));
        } else {
          // La sesión y el día no se usan acá: la app se queda con la copia guardada.
          req.response.statusCode = 503;
        }
        await req.response.close();
      });
      SharedPreferences.setMockInitialValues({
        'baseUrl': 'http://127.0.0.1:${servidor.port}',
        'deviceToken': 'mk_de_prueba',
        'operador': 'Raquel',
        'modoMeson': 'fila',
        'diaCache': jsonEncode(diaJson()),
      });
    });

    tearDown(() => servidor.close(force: true));

    test('el Ok reemplaza el ticket en el día y lo guarda', () async {
      respuestas.add(respuestaOk());
      final estado = AppState(LocalStore());
      await estado.iniciar();
      var avisos = 0;
      estado.addListener(() => avisos++);

      final t = estado.dia!.tickets.first;
      final r = await estado.cambiarOpcion(t, 'o3');

      expect(r.resultado, ResultadoCambiar.ok);
      expect(pedidos.single, {
        'ticket': 'tok-ana',
        'menuItemId': 'o3',
        'sobrecupo': false,
        'operator': 'Raquel',
        'device': 'mk_de_prueba',
      });
      expect(estado.dia!.tickets.first.opcion, 'Vegetariano');
      expect(estado.dia!.opciones.firstWhere((o) => o.id == 'o3').tomados, 4);
      expect(estado.dia!.opciones.firstWhere((o) => o.id == 'o1').tomados, 11);
      expect(avisos, greaterThan(0), reason: 'la lista y el resumen se tienen que redibujar');
      expect(estado.pendientes, 0);

      // La copia guardada ya trae el cambio: sobrevive a cerrar la app.
      final guardado = await LocalStore().diaGuardado();
      expect(guardado!.tickets.first.opcion, 'Vegetariano');
      estado.dispose();
    });

    test('sin cupo no toca nada y el reenvío en sobrecupo sí', () async {
      respuestas.add({'status': 'SinCupo', 'mensaje': 'No quedan.', 'sobrecupoPosible': true});
      respuestas.add({
        ...respuestaOk(),
        'sobrecupo': true,
        'opcion': {'id': 'o2', 'nombre': 'Pescado'},
        'ticket': ticketJson(opcion: 'Pescado'),
        'opciones': [
          {'id': 'o1', 'name': 'Cazuela', 'quota': 80, 'reserved': 11},
          {'id': 'o2', 'name': 'Pescado', 'quota': 20, 'reserved': 21},
        ],
      });
      final estado = AppState(LocalStore());
      await estado.iniciar();
      final t = estado.dia!.tickets.first;

      final primera = await estado.cambiarOpcion(t, 'o2');
      expect(primera.resultado, ResultadoCambiar.sinCupo);
      expect(primera.sobrecupoPosible, isTrue);
      expect(estado.dia!.tickets.first.opcion, 'Cazuela');

      final segunda = await estado.cambiarOpcion(t, 'o2', sobrecupo: true);
      expect(segunda.resultado, ResultadoCambiar.ok);
      expect(segunda.sobrecupo, isTrue);
      expect(pedidos.last['sobrecupo'], isTrue);
      expect(estado.dia!.tickets.first.opcion, 'Pescado');
      expect(quedanDe(estado.dia!.opciones.firstWhere((o) => o.id == 'o2')), 0);
      estado.dispose();
    });
  });

  test('sin señal no se cambia ni se encola', () async {
    SharedPreferences.setMockInitialValues({
      'baseUrl': 'http://127.0.0.1:1',
      'deviceToken': 'mk_de_prueba',
      'operador': 'Raquel',
      'modoMeson': 'fila',
      'diaCache': jsonEncode(diaJson()),
    });
    final estado = AppState(LocalStore());
    await estado.iniciar();

    final r = await estado.cambiarOpcion(estado.dia!.tickets.first, 'o3');
    expect(r.resultado, ResultadoCambiar.sinConexion);
    expect(estado.dia!.tickets.first.opcion, 'Cazuela');
    expect(estado.pendientes, 0, reason: 'un cambio a ciegas no se encola');
    estado.dispose();
  });
}
