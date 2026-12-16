import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../qr_rotativo.dart';
import 'models.dart';

/// Cliente de la API de la fila. Toda petición va con el token del dispositivo: acá no hay
/// usuario ni clave, porque el equipo lo usan varios turnos y pedir credenciales en cada
/// almuerzo detiene la fila.
class ApiClient {
  ApiClient({required this.baseUrl, this.token});

  final String baseUrl;
  final String? token;

  static const _tiempoLimite = Duration(seconds: 12);

  Map<String, String> get _cabeceras => {
        'Content-Type': 'application/json',
        if (token != null) 'X-Makki-Device': token!,
      };

  Uri _uri(String ruta) => Uri.parse('$baseUrl$ruta');

  /// Canjea el código de enrolamiento por el token del dispositivo. El token se entrega una
  /// sola vez: si se pierde, hay que pedir un código nuevo desde el panel.
  static Future<String> enrolar({
    required String baseUrl,
    required String codigo,
    required String infoEquipo,
  }) async {
    final r = await http
        .post(
          Uri.parse('$baseUrl/api/line/enroll'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'code': codigo, 'deviceInfo': infoEquipo}),
        )
        .timeout(_tiempoLimite);

    final cuerpo = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    if (r.statusCode != 200) {
      throw Exception(cuerpo['error'] as String? ?? 'No se pudo enrolar el equipo.');
    }
    return cuerpo['token'] as String;
  }

  Future<Sesion> sesion() async {
    final r = await http.get(_uri('/api/line/session'), headers: _cabeceras).timeout(_tiempoLimite);
    if (r.statusCode != 200) throw Exception('Sesión rechazada (${r.statusCode}).');
    return Sesion.desdeJson(jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>);
  }

  /// Baja el día completo. Es la única descarga: después la app trabaja contra esta copia.
  Future<DiaDeTrabajo> dia() async {
    final r = await http.get(_uri('/api/line/today'), headers: _cabeceras).timeout(_tiempoLimite);
    if (r.statusCode != 200) throw Exception('No se pudo bajar el día (${r.statusCode}).');
    return DiaDeTrabajo.desdeJson(jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>);
  }

  /// Las claves de HOY del QR rotativo de las empresas de este local, para validar sin señal (#320).
  /// Null si el servidor todavía no lo tiene (404): la app sigue como antes.
  Future<ClavesDelDia?> clavesDelDia() async {
    final r = await http.get(_uri('/api/line/claves-del-dia'), headers: _cabeceras).timeout(_tiempoLimite);
    if (r.statusCode == 404) return null;
    if (r.statusCode != 200) throw Exception('No se pudieron bajar las claves del día (${r.statusCode}).');
    return ClavesDelDia.desdeServidor(
        jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>, DateTime.now().toUtc());
  }

  /// Marca un ticket. [enCaja] cambia lo que el servidor registra: en la caja el ticket se
  /// gasta en otros productos, no en el almuerzo, y el informe del mes tiene que separarlos.
  /// [monto] es el total de la compra; si supera el valor del ticket, el servidor cobra solo
  /// hasta ahí y la diferencia la paga la persona.
  Future<RespuestaMarca> marcar(String ticket, String operador,
      {DateTime? cuandoUtc, bool enCaja = false, num? monto}) async {
    final r = await http
        .post(
          _uri('/api/line/consume'),
          headers: _cabeceras,
          body: jsonEncode({
            'ticket': ticket,
            'operator': operador,
            if (cuandoUtc != null) 'atUtc': cuandoUtc.toIso8601String(),
            if (enCaja) 'enCaja': true,
            if (monto != null) 'monto': monto,
          }),
        )
        .timeout(_tiempoLimite);

    if (r.statusCode != 200) throw ErrorDelServidor('Error del servidor', r.statusCode);

    final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    final t = j['ticket'] is Map<String, dynamic> ? Ticket.desdeJson(j['ticket'] as Map<String, dynamic>) : null;
    return RespuestaMarca.desdeJson(j, interpretar(j['status'] as String?), t);
  }

  /// Anota a alguien desde el mesón. [sobrecupo] suma una ración cuando la opción está llena.
  Future<RespuestaAnotar> anotar({
    required String menuItemId,
    required String nombre,
    String? empresaId,
    String? otraEmpresa,
    String? correo,
    String? comentario,
    bool paraLlevar = false,
    bool sobrecupo = false,
    String? operador,
  }) async {
    final r = await http
        .post(
          _uri('/api/line/anotar'),
          headers: _cabeceras,
          body: jsonEncode({
            'menuItemId': menuItemId,
            'personName': nombre,
            if (empresaId != null) 'clientId': empresaId,
            if (otraEmpresa != null && otraEmpresa.isNotEmpty) 'otherClientName': otraEmpresa,
            if (correo != null && correo.isNotEmpty) 'email': correo,
            if (comentario != null && comentario.isNotEmpty) 'comment': comentario,
            'paraLlevar': paraLlevar,
            'sobrecupo': sobrecupo,
            if (operador != null) 'operator': operador,
          }),
        )
        .timeout(_tiempoLimite);

    if (r.statusCode != 200) {
      final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      return RespuestaAnotar(ResultadoAnotar.error, mensaje: j['error'] as String?);
    }

    final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    return switch (j['status'] as String?) {
      'Ok' => RespuestaAnotar(ResultadoAnotar.ok,
          codigo: (j['ticket'] as Map<String, dynamic>?)?['code'] as String?,
          sobrecupo: j['sobrecupo'] as bool? ?? false),
      'SinCupo' => RespuestaAnotar(ResultadoAnotar.sinCupo, mensaje: j['mensaje'] as String?),
      'MenuClosed' => const RespuestaAnotar(ResultadoAnotar.cerrada),
      _ => RespuestaAnotar(ResultadoAnotar.error, mensaje: j['mensaje'] as String?),
    };
  }

  /// Anula una reserva desde el mesón.
  ///
  /// No se encola para después: anular es una decisión que hay que confirmar con el servidor
  /// —puede que la persona ya haya pasado por la fila en otro equipo— y una anulación
  /// aplicada a ciegas deja a alguien sin almuerzo comprado.
  Future<RespuestaAnular> anular(String ticket, String operador) async {
    final r = await http
        .post(
          _uri('/api/line/anular'),
          headers: _cabeceras,
          body: jsonEncode({'ticket': ticket, 'operator': operador}),
        )
        .timeout(_tiempoLimite);

    if (r.statusCode != 200) {
      return const RespuestaAnular(ResultadoAnular.error);
    }

    final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    final mensaje = j['mensaje'] as String?;
    return switch (j['status'] as String?) {
      'Ok' => const RespuestaAnular(ResultadoAnular.ok),
      'Cancelled' => RespuestaAnular(ResultadoAnular.yaAnulada, mensaje: mensaje),
      'AlreadyConsumed' => RespuestaAnular(ResultadoAnular.yaServida, mensaje: mensaje),
      'NotFound' => RespuestaAnular(ResultadoAnular.noEncontrada, mensaje: mensaje),
      'MenuClosed' => RespuestaAnular(ResultadoAnular.diaCerrado, mensaje: mensaje),
      _ => RespuestaAnular(ResultadoAnular.error, mensaje: mensaje),
    };
  }

  /// Cambia la opción de una reserva desde el mesón. [sobrecupo] la cambia aunque la opción
  /// nueva esté llena, sumando una ración: se manda solo después de que el mesón lo confirme.
  ///
  /// Como anular, no se encola: el cupo vive en el servidor y un cambio aplicado a ciegas
  /// puede quitarle a otro la última ración.
  Future<RespuestaCambiar> cambiarOpcion(
    String ticket,
    String menuItemId, {
    bool sobrecupo = false,
    String? operador,
  }) async {
    final r = await http
        .post(
          _uri('/api/line/cambiar'),
          headers: _cabeceras,
          body: jsonEncode({
            'ticket': ticket,
            'menuItemId': menuItemId,
            'sobrecupo': sobrecupo,
            if (operador != null) 'operator': operador,
          }),
        )
        .timeout(_tiempoLimite);

    Map<String, dynamic>? j;
    try {
      j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      j = null;
    }

    if (r.statusCode != 200 || j == null) {
      return RespuestaCambiar(ResultadoCambiar.error,
          mensaje: j?['error'] as String? ?? 'No se pudo cambiar (${r.statusCode}).');
    }
    return RespuestaCambiar.desdeJson(j);
  }

  /// Envía de una vez lo marcado sin señal, con la hora real de cada marca.
  ///
  /// Devuelve lo que dijo el servidor de cada marca. Importa sobre todo lo rechazado: una marca
  /// rechazada —sin ticket, anulada, de otro día— se perdería en silencio si solo se contara, y
  /// quien atendió nunca sabría a quién no se le registró el almuerzo.
  Future<({int aplicadas, List<ResultadoDeSincronia> resultados})> sincronizar(
      List<MarcaPendiente> marcas) async {
    if (marcas.isEmpty) return (aplicadas: 0, resultados: <ResultadoDeSincronia>[]);
    final r = await http
        .post(
          _uri('/api/line/sync'),
          headers: _cabeceras,
          body: jsonEncode({'marks': marcas.map((m) => m.aJson()).toList()}),
        )
        .timeout(const Duration(seconds: 30));

    if (r.statusCode != 200) throw ErrorDelServidor('No se pudo sincronizar', r.statusCode);
    final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;

    // Cada marca trae su resultado con nombre y opción: con eso la tablet dice A QUIÉN no se le
    // registró el almuerzo, no solo cuántos.
    final resultados = ((j['results'] as List?) ?? [])
        .whereType<Map<String, dynamic>>()
        .map(ResultadoDeSincronia.desdeJson)
        .toList();

    return (aplicadas: (j['applied'] as num?)?.toInt() ?? resultados.length, resultados: resultados);
  }

  /// Traduce el estado que manda el servidor. Lo que no se reconoce se trata como «no
  /// existe», que es el mensaje más seguro: nunca hace servir un almuerzo por equivocación.
  static ResultadoMarca interpretar(String? estado) => switch (estado) {
        'Ok' => ResultadoMarca.ok,
        'AlreadyConsumed' => ResultadoMarca.yaConsumido,
        'Cancelled' => ResultadoMarca.anulado,
        'WrongDay' => ResultadoMarca.otroDia,
        'Desactivado' => ResultadoMarca.desactivado,
        'ValeCobrado' => ResultadoMarca.valeCobrado,
        'ValeYaUsado' => ResultadoMarca.valeYaUsado,
        'ValeReservado' => ResultadoMarca.valeReservado,
        'SinTicket' => ResultadoMarca.sinTicket,
        'SoloParaAlmuerzo' => ResultadoMarca.soloParaAlmuerzo,
        'Vencido' => ResultadoMarca.vencido,
        'QrVencido' => ResultadoMarca.qrVencido,
        'QrNoValido' => ResultadoMarca.qrNoValido,
        'QrFijoNoAdmitido' => ResultadoMarca.qrFijoNoAdmitido,
        _ => ResultadoMarca.noExiste,
      };
}

/// El servidor contestó, pero no con un 200. Se dice el código porque no es lo mismo un 4xx —el
/// servidor no hizo nada— que un 5xx, que puede llegar después de que ya hizo parte del trabajo.
class ErrorDelServidor implements Exception {
  const ErrorDelServidor(this.texto, this.status);

  final String texto;
  final int status;

  @override
  String toString() => 'Exception: $texto ($status).';
}

/// Si una petición que falló puede haber llegado igual al servidor (y haberse aplicado).
///
/// Solo se descarta cuando es seguro que no salió del equipo: no había red, no se encontró el
/// servidor o rechazó la conexión, o contestó un 4xx. Un tiempo agotado, una conexión cortada a
/// medias o un 5xx pueden llegar DESPUÉS de que el servidor guardó la marca: ahí no se sabe. Lo que
/// no se reconoce también cuenta como «puede haber llegado», que es lo prudente (ver
/// `MarcaPendiente.puedeHaberLlegado`).
bool puedeHaberLlegado(Object e) {
  if (e is ErrorDelServidor) return e.status >= 500;
  if (e is TimeoutException) return true;
  if (e is SocketException || e is http.ClientException) {
    final texto = e.toString().toLowerCase();
    const sinSalir = [
      'failed host lookup',
      'network is unreachable',
      'no route to host',
      'connection refused',
      'no address associated',
    ];
    return !sinSalir.any(texto.contains);
  }
  return true;
}
