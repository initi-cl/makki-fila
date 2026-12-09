import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// El QR del ticket que cambia cada 30 segundos (#320). La cuenta es la misma del servidor y está
/// descrita en docs/qr-rotativo.md del repositorio makki. Lo arma el celular sin llamar a nadie; la
/// tablet lo valida sin señal con la clave del día que bajó (`/api/line/claves-del-dia`).
///
/// Formato: `MK2-<CODIGO>-<PASO>-<CIFRAS>`. El código va sin guion (`K7M4QP`), aunque también se
/// acepta con él, en minúsculas y con `'`, `?` o `_` en vez de `-`: así llegan a veces desde un lector
/// configurado con otro teclado.
class QrRotativo {
  QrRotativo._();

  static const segundosPorPaso = 30;

  static final _formato = RegExp(r'^MK2-([A-Z0-9]{3}-?[A-Z0-9]{3})-([0-9]{1,12})-([0-9]{8})$');

  /// Lee el texto del QR. Null si no es un QR rotativo (un QR fijo, un código dictado…).
  static LecturaRotativa? leer(String texto) {
    final t = texto.trim().toUpperCase().replaceAll(RegExp(r"['?_]"), '-');
    final m = _formato.firstMatch(t);
    if (m == null) return null;
    return LecturaRotativa(
      codigo: m.group(1)!.replaceAll('-', ''),
      paso: int.parse(m.group(2)!),
      cifras: m.group(3)!,
    );
  }

  /// El paso de tiempo de un instante: segundos Unix / 30.
  static int pasoDe(DateTime utc) => utc.millisecondsSinceEpoch ~/ 1000 ~/ segundosPorPaso;

  /// Un GUID como lo escribe el servidor en formato «N»: 32 hexadecimales en minúscula.
  static String guidN(String guid) => guid.toLowerCase().replaceAll('-', '');

  /// La clave del día de una empresa. La tablet nunca la calcula (no tiene la clave de la empresa):
  /// está acá para probar la cuenta contra los vectores de referencia.
  static List<int> claveDelDia(List<int> claveEmpresa, String empresaId, String fecha) =>
      Hmac(sha256, claveEmpresa).convert(utf8.encode('MK-QR|${guidN(empresaId)}|$fecha')).bytes;

  /// El secreto de un ticket: solo sirve para el QR de ese ticket y de ese día.
  static List<int> secretoDelTicket(List<int> claveDelDia, String valeId, String dinerId) =>
      Hmac(sha256, claveDelDia).convert(utf8.encode('${guidN(valeId)}|${guidN(dinerId)}')).bytes;

  /// Las 8 cifras de un paso: HOTP (RFC 4226) con HMAC-SHA256.
  static String cifras(List<int> secreto, int paso) {
    final mensaje = ByteData(8)..setUint64(0, paso, Endian.big);
    final h = Hmac(sha256, secreto).convert(mensaje.buffer.asUint8List()).bytes;
    final o = h[31] & 0x0f;
    final bin = ((h[o] & 0x7f) << 24) | (h[o + 1] << 16) | (h[o + 2] << 8) | h[o + 3];
    return (bin % 100000000).toString().padLeft(8, '0');
  }

  /// Juzga una lectura: las cifras tienen que calzar con su paso, y ese paso estar a lo más a
  /// [ventana] pasos de la hora de la lectura.
  static Veredicto validar(LecturaRotativa lectura, List<int> secreto, DateTime cuandoUtc,
      {int ventana = 1}) {
    if (!_iguales(cifras(secreto, lectura.paso), lectura.cifras)) return Veredicto.noValido;
    return (lectura.paso - pasoDe(cuandoUtc)).abs() <= ventana ? Veredicto.valido : Veredicto.vencido;
  }

  /// Compara sin cortar en la primera diferencia, como el servidor.
  static bool _iguales(String a, String b) {
    if (a.length != b.length) return false;
    var d = 0;
    for (var i = 0; i < a.length; i++) {
      d |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return d == 0;
  }
}

enum Veredicto { valido, vencido, noValido }

class LecturaRotativa {
  const LecturaRotativa({required this.codigo, required this.paso, required this.cifras});

  /// El código del ticket, normalizado: 6 caracteres sin guion.
  final String codigo;
  final int paso;
  final String cifras;
}

/// Lo que baja la tablet para validar sin señal: la clave de HOY de cada empresa con QR rotativo y
/// los tickets de hoy. Solo sirve el día que dice [fecha]: la de otro día se descarta.
class ClavesDelDia {
  ClavesDelDia({
    required this.fecha,
    required this.ventana,
    required this.serverUtc,
    required this.bajadoUtc,
    required this.claves,
    required this.tickets,
    Set<String>? usados,
  }) : usados = usados ?? <String>{};

  /// El día de Chile, `yyyy-MM-dd`.
  final String fecha;
  final int ventana;

  /// La hora del servidor y la de la tablet al bajarlas: con la diferencia se corrige el reloj de la
  /// tablet, que puede estar corrido.
  final DateTime serverUtc;
  final DateTime bajadoUtc;

  /// empresaId (formato N) → clave del día.
  final Map<String, List<int>> claves;

  /// código normalizado → ticket.
  final Map<String, TicketRotativo> tickets;

  /// Los vales que esta tablet ya dio por usados hoy sin señal, para no servir dos veces el mismo
  /// ticket antes de sincronizar (los ligados a una reserva ya lo dice la copia del día).
  final Set<String> usados;

  Duration get desfase => serverUtc.difference(bajadoUtc);

  TicketRotativo? ticket(String codigo) => tickets[codigo];

  List<int>? claveDe(String empresaId) => claves[QrRotativo.guidN(empresaId)];

  static String _codigo(String c) => c.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  factory ClavesDelDia.desdeServidor(Map<String, dynamic> j, DateTime bajadoUtc) {
    final claves = <String, List<int>>{};
    for (final e in (j['empresas'] as List? ?? const [])) {
      final m = e as Map<String, dynamic>;
      claves[QrRotativo.guidN(m['empresaId'] as String)] = base64.decode(m['claveDelDia'] as String);
    }
    final tickets = <String, TicketRotativo>{};
    for (final t in (j['tickets'] as List? ?? const [])) {
      final r = TicketRotativo.desdeJson(t as Map<String, dynamic>);
      tickets[r.codigo] = r;
    }
    return ClavesDelDia(
      fecha: j['fecha'] as String,
      ventana: (j['ventana'] as num?)?.toInt() ?? 1,
      serverUtc: DateTime.parse(j['serverUtc'] as String).toUtc(),
      bajadoUtc: bajadoUtc,
      claves: claves,
      tickets: tickets,
    );
  }

  Map<String, dynamic> aJson() => {
        'fecha': fecha,
        'ventana': ventana,
        'serverUtc': serverUtc.toIso8601String(),
        'bajadoUtc': bajadoUtc.toIso8601String(),
        'empresas': [
          for (final e in claves.entries) {'empresaId': e.key, 'claveDelDia': base64.encode(e.value)}
        ],
        'tickets': [for (final t in tickets.values) t.aJson()],
        'usados': usados.toList(),
      };

  factory ClavesDelDia.desdeJson(Map<String, dynamic> j) {
    final base = ClavesDelDia.desdeServidor(j, DateTime.parse(j['bajadoUtc'] as String).toUtc());
    base.usados.addAll(((j['usados'] as List?) ?? const []).cast<String>());
    return base;
  }

  /// Las mismas claves con lo que ya se usó hoy (al bajar de nuevo no se olvida).
  ClavesDelDia conUsadosDe(ClavesDelDia? anterior) {
    if (anterior != null && anterior.fecha == fecha) usados.addAll(anterior.usados);
    return this;
  }
}

class TicketRotativo {
  const TicketRotativo({
    required this.codigo,
    required this.valeId,
    required this.dinerId,
    required this.empresaId,
    required this.persona,
    this.bookingId,
  });

  final String codigo;
  final String valeId;
  final String dinerId;
  final String empresaId;
  final String persona;

  /// La reserva hecha con ese ticket, si la hay: entonces se sirve contra la copia del día.
  final String? bookingId;

  factory TicketRotativo.desdeJson(Map<String, dynamic> j) => TicketRotativo(
        codigo: ClavesDelDia._codigo(j['codigo'] as String),
        valeId: j['valeId'] as String,
        dinerId: j['dinerId'] as String,
        empresaId: j['empresaId'] as String,
        persona: j['persona'] as String? ?? '',
        bookingId: j['bookingId'] as String?,
      );

  Map<String, dynamic> aJson() => {
        'codigo': codigo,
        'valeId': valeId,
        'dinerId': dinerId,
        'empresaId': empresaId,
        'persona': persona,
        'bookingId': bookingId,
      };
}
