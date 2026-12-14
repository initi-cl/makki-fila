import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:makki_fila/src/api/models.dart';
import 'package:makki_fila/src/app_state.dart';
import 'package:makki_fila/src/data/local_store.dart';
import 'package:makki_fila/src/qr_rotativo.dart';
import 'package:shared_preferences/shared_preferences.dart';

String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join().toUpperCase();

/// El QR rotativo (#320) con los vectores de referencia de docs/qr-rotativo.md del repositorio makki:
/// la tablet tiene que llegar exactamente a las mismas cifras que el servidor y que el celular.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final claveEmpresa = base64.decode('AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=');
  const empresaId = '11111111-2222-3333-4444-555555555555';
  const valeId = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
  const dinerId = '99999999-8888-7777-6666-555555555555';
  const fecha = '2026-12-09';

  group('la cuenta, contra los vectores', () {
    final claveDelDia = QrRotativo.claveDelDia(claveEmpresa, empresaId, fecha);
    final secreto = QrRotativo.secretoDelTicket(claveDelDia, valeId, dinerId);

    test('clave del día y secreto del ticket', () {
      expect(hex(claveDelDia), 'CCD676FD1FD00DDB150D3713B8A026552B926A89469AFAAFD3D1FDC035B403DD');
      expect(hex(secreto), '2BD647F8A15F168D2F77BD9A886B5AE2A8811294E31099784AAE65F7DAA2644E');
    });

    test('paso y cifras', () {
      expect(QrRotativo.pasoDe(DateTime.utc(2026, 12, 9, 15, 0, 7)), 59894280);
      expect(QrRotativo.cifras(secreto, 59894280), '33819808');
      expect(QrRotativo.cifras(secreto, 59894281), '31928734');
    });

    test('valida ±1 paso y nada más', () {
      final l = QrRotativo.leer('MK2-K7M4QP-59894280-33819808')!;
      final t0 = DateTime.utc(2026, 12, 9, 15, 0, 7);
      expect(QrRotativo.validar(l, secreto, t0), Veredicto.valido);
      expect(QrRotativo.validar(l, secreto, t0.add(const Duration(seconds: 30))), Veredicto.valido);
      expect(QrRotativo.validar(l, secreto, t0.subtract(const Duration(seconds: 30))), Veredicto.valido);
      expect(QrRotativo.validar(l, secreto, t0.add(const Duration(seconds: 60))), Veredicto.vencido);
      final malo = QrRotativo.leer('MK2-K7M4QP-59894280-33819809')!;
      expect(QrRotativo.validar(malo, secreto, t0), Veredicto.noValido);
      // El secreto de otro ticket no sirve para este.
      final otro = QrRotativo.secretoDelTicket(claveDelDia, valeId, '00000000-0000-0000-0000-000000000000');
      expect(QrRotativo.validar(l, otro, t0), Veredicto.noValido);
    });
  });

  group('lectura del texto', () {
    test('acepta lo que manda un lector con otro teclado', () {
      for (final texto in [
        'MK2-K7M4QP-59894280-33819808',
        'mk2-k7m4qp-59894280-33819808',
        "MK2'K7M4QP'59894280'33819808",
        'MK2?K7M4QP?59894280?33819808',
        'MK2_K7M4QP_59894280_33819808',
        'MK2-K7M-4QP-59894280-33819808',
        '  MK2-K7M4QP-59894280-33819808\n',
      ]) {
        final l = QrRotativo.leer(texto);
        expect(l, isNotNull, reason: texto);
        expect(l!.codigo, 'K7M4QP');
        expect(l.paso, 59894280);
        expect(l.cifras, '33819808');
      }
    });

    test('un QR fijo o un código no es rotativo', () {
      expect(QrRotativo.leer('https://casino.makki.cl/m/x/t/tok-ana'), isNull);
      expect(QrRotativo.leer('ABC123'), isNull);
      expect(QrRotativo.leer('MK2-K7M4QP-59894280-3381980'), isNull);
    });
  });

  group('sin señal, en la tablet', () {
    // El servidor de estas pruebas no existe (puerto 1): cada llamada falla como sin red.
    final claveDelDiaHoy = (String hoy) => QrRotativo.claveDelDia(claveEmpresa, empresaId, hoy);
    String fechaDe(DateTime l) =>
        '${l.year.toString().padLeft(4, '0')}-${l.month.toString().padLeft(2, '0')}-${l.day.toString().padLeft(2, '0')}';

    Map<String, Object> equipo(DateTime ahora, {String? bookingId, String? fechaClaves}) {
      final hoy = fechaClaves ?? fechaDe(ahora);
      return {
        'baseUrl': 'http://127.0.0.1:1',
        'deviceToken': 'mk_de_prueba',
        'operador': 'Raquel',
        'modoMeson': 'fila',
        'diaCache': jsonEncode({
          'date': hoy,
          'unitName': 'Casino Bernardino',
          'status': 'publicada',
          'notes': null,
          'options': [
            {'id': 'o1', 'name': 'Cazuela', 'quota': 80, 'reserved': 12},
          ],
          'tickets': [
            {
              'id': 'b1', 'code': 'RES111', 'token': 'tok-ana', 'personName': 'Ana Pérez',
              'area': null, 'clientName': 'Yadran', 'selfManaged': false,
              'optionName': 'Cazuela', 'state': 'vigente', 'consumedUtc': null, 'comment': null,
            },
          ],
        }),
        'clavesDelDia': jsonEncode({
          'fecha': hoy,
          'ventana': 1,
          'serverUtc': ahora.toUtc().toIso8601String(),
          'bajadoUtc': ahora.toUtc().toIso8601String(),
          'empresas': [
            {'empresaId': empresaId, 'claveDelDia': base64.encode(claveDelDiaHoy(hoy))}
          ],
          'tickets': [
            {
              'codigo': 'K7M-4QP', 'valeId': valeId, 'dinerId': dinerId, 'empresaId': empresaId,
              'persona': 'Ana Pérez', 'bookingId': bookingId,
            }
          ],
          'usados': <String>[],
        }),
      };
    }

    String qrDe(DateTime ahora, {int corrimiento = 0, String? hoy}) {
      final secreto =
          QrRotativo.secretoDelTicket(claveDelDiaHoy(hoy ?? fechaDe(ahora)), valeId, dinerId);
      final paso = QrRotativo.pasoDe(ahora.toUtc()) + corrimiento;
      return 'MK2-K7M4QP-$paso-${QrRotativo.cifras(secreto, paso)}';
    }

    test('un QR rotativo válido se sirve, se encola tal cual y no se sirve dos veces', () async {
      final ahora = DateTime.now();
      SharedPreferences.setMockInitialValues(equipo(ahora));
      final estado = AppState(LocalStore(), reloj: () => ahora);
      await estado.iniciar();
      expect(estado.claves, isNotNull);

      final qr = qrDe(ahora);
      final r = await estado.marcar(qr);
      expect(r.resultado, ResultadoMarca.ok);
      expect(r.persona, 'Ana Pérez');
      // Sin reserva ligada no hay plato que mostrar: la pantalla dice «Sin reserva».
      expect(r.opcionElegida, isNull);
      expect(estado.pendientes, 1);
      expect(estado.cola.single.ticket, qr);

      // El mismo ticket, con el QR del paso siguiente: ya se usó.
      final otraVez = await estado.marcar(qrDe(ahora, corrimiento: 1));
      expect(otraVez.resultado, ResultadoMarca.yaConsumido);
      expect(estado.pendientes, 1);
      estado.dispose();
    });

    test('con reserva, se sirve esa reserva de la copia del día', () async {
      final ahora = DateTime.now();
      SharedPreferences.setMockInitialValues(equipo(ahora, bookingId: 'b1'));
      final estado = AppState(LocalStore(), reloj: () => ahora);
      await estado.iniciar();

      final r = await estado.marcar(qrDe(ahora));
      expect(r.resultado, ResultadoMarca.ok);
      expect(r.ticket!.id, 'b1');
      // Sin señal, el nombre y la opción salen de la copia del día.
      expect(r.nombre, 'Ana Pérez');
      expect(r.opcionElegida, 'Cazuela');
      expect(estado.dia!.tickets.single.estado, EstadoTicket.servido);
      estado.dispose();
    });

    test('un pantallazo vencido no pasa', () async {
      final ahora = DateTime.now();
      SharedPreferences.setMockInitialValues(equipo(ahora));
      final estado = AppState(LocalStore(), reloj: () => ahora);
      await estado.iniciar();

      final r = await estado.marcar(qrDe(ahora, corrimiento: -4));
      expect(r.resultado, ResultadoMarca.qrVencido);
      expect(estado.pendientes, 0);
      estado.dispose();
    });

    test('cifras falsas no pasan', () async {
      final ahora = DateTime.now();
      SharedPreferences.setMockInitialValues(equipo(ahora));
      final estado = AppState(LocalStore(), reloj: () => ahora);
      await estado.iniciar();

      final paso = QrRotativo.pasoDe(ahora.toUtc());
      final r = await estado.marcar('MK2-K7M4QP-$paso-00000000');
      expect(r.resultado, ResultadoMarca.qrNoValido);
      expect(estado.pendientes, 0);
      estado.dispose();
    });

    test('el reloj corrido de la tablet se corrige con la hora del servidor', () async {
      final ahora = DateTime.now();
      final datos = equipo(ahora);
      // La tablet atrasa 5 minutos: cuando bajó las claves, el servidor decía 5 min más.
      final claves = jsonDecode(datos['clavesDelDia'] as String) as Map<String, dynamic>;
      claves['serverUtc'] = ahora.toUtc().add(const Duration(minutes: 5)).toIso8601String();
      datos['clavesDelDia'] = jsonEncode(claves);
      SharedPreferences.setMockInitialValues(datos);
      final estado = AppState(LocalStore(), reloj: () => ahora);
      await estado.iniciar();

      // El celular muestra el QR de la hora verdadera.
      final r = await estado.marcar(qrDe(ahora.add(const Duration(minutes: 5))));
      expect(r.resultado, ResultadoMarca.ok);
      estado.dispose();
    });

    test('las claves de otro día no se usan ni se quedan en la tablet', () async {
      final ahora = DateTime.now();
      SharedPreferences.setMockInitialValues(equipo(ahora, fechaClaves: '2020-01-01'));
      final estado = AppState(LocalStore(), reloj: () => ahora);
      await estado.iniciar();
      expect(estado.claves, isNull);
      final p = await SharedPreferences.getInstance();
      expect(p.getString('clavesDelDia'), isNull);

      final r = await estado.marcar(qrDe(ahora, hoy: '2020-01-01'));
      expect(r.resultado, isNot(ResultadoMarca.ok));
      estado.dispose();
    });

    test('un QR fijo sigue funcionando como siempre', () async {
      final ahora = DateTime.now();
      SharedPreferences.setMockInitialValues(equipo(ahora));
      final estado = AppState(LocalStore(), reloj: () => ahora);
      await estado.iniciar();

      final r = await estado.marcar('tok-ana');
      expect(r.resultado, ResultadoMarca.ok);
      expect(r.ticket!.persona, 'Ana Pérez');
      estado.dispose();
    });
  });
}
