import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Size;

import 'api/api_client.dart';
import 'api/models.dart';
import 'data/local_store.dart';
import 'orden.dart';
import 'qr_rotativo.dart';

/// Resoluciones que se le pueden pedir a la cámara.
///
/// Existe esta lista porque hay tablets —las rugerizadas baratas sobre todo— cuyo driver
/// entrega el cuadro con un ancho de fila que no calza con la resolución que dice tener, y la
/// pantalla muestra bandas de colores en vez de la imagen. Cambiar la resolución lo arregla,
/// pero cuál funciona depende del equipo, así que se elige en el equipo y no en el código:
/// nadie puede esperar un APK nuevo con la fila formada.
enum ResolucionCamara {
  automatica('Automática', null),
  media('1280 × 720', Size(1280, 720)),
  alta('1920 × 1080', Size(1920, 1080)),
  baja('640 × 480', Size(640, 480));

  const ResolucionCamara(this.etiqueta, this.tamano);

  final String etiqueta;
  final Size? tamano;
}

/// En qué está atendiendo el equipo.
///
/// No es un detalle de pantalla: en la fila se entrega el almuerzo del día y en la caja se
/// gasta el ticket en otros productos. El informe del mes los separa, así que el equipo tiene
/// que declarar en cuál está antes de marcar.
enum ModoMeson { fila, caja }

/// Estado de la app. Manda la copia local: se marca contra ella y el servidor se entera
/// después. Así la fila nunca se detiene porque el wifi del casino se cayó.
class AppState extends ChangeNotifier {
  AppState(this._store, {DateTime Function()? reloj}) : _reloj = reloj ?? DateTime.now;

  final DateTime Function() _reloj;

  /// Las claves de hoy del QR rotativo (#320): con ellas se valida sin señal.
  ClavesDelDia? claves;

  /// La hora de ahora corregida con la del servidor: el reloj de la tablet puede estar corrido.
  DateTime get _ahoraUtc => _reloj().toUtc().add(claves?.desfase ?? Duration.zero);

  /// El día de Chile de la tablet, `yyyy-MM-dd`.
  String get _hoy {
    final l = _reloj().add(claves?.desfase ?? Duration.zero);
    return '${l.year.toString().padLeft(4, '0')}-${l.month.toString().padLeft(2, '0')}-${l.day.toString().padLeft(2, '0')}';
  }

  final LocalStore _store;

  String? baseUrl;
  String? _token;
  String operador = '';
  ModoMeson modo = ModoMeson.fila;
  OrdenLista orden = OrdenLista.alfabetico;
  ResolucionCamara resolucion = ResolucionCamara.automatica;
  bool camaraFrontal = false;
  Sesion? sesion;
  DiaDeTrabajo? dia;
  List<MarcaPendiente> cola = [];

  /// Marcas hechas sin señal que el servidor no aceptó. Quedan a la vista hasta que alguien
  /// las cierre ([descartarRechazos]): esa persona comió y su almuerzo no quedó registrado.
  List<MarcaRechazada> rechazos = [];
  bool cargando = false;
  String? error;

  Timer? _reintentos;
  int _vueltas = 0;

  bool get enrolado => _token != null && baseUrl != null;
  int get pendientes => cola.length;

  ApiClient get _api => ApiClient(baseUrl: baseUrl!, token: _token);

  Future<void> iniciar() async {
    baseUrl = await _store.baseUrl();
    _token = await _store.token();
    operador = await _store.operador();
    modo = await _store.modo() == ModoMeson.caja.name ? ModoMeson.caja : ModoMeson.fila;
    final ordenGuardado = await _store.orden();
    orden = OrdenLista.values.firstWhere((o) => o.name == ordenGuardado,
        orElse: () => OrdenLista.alfabetico);
    final guardada = await _store.resolucion();
    resolucion = ResolucionCamara.values.firstWhere((r) => r.name == guardada,
        orElse: () => ResolucionCamara.automatica);
    camaraFrontal = await _store.camaraFrontal();
    cola = await _store.cola();
    rechazos = await _store.rechazos();
    dia = await _store.diaGuardado();
    claves = await _store.claves(_hoy);
    notifyListeners();

    if (enrolado) {
      // El refresco va justo después: no hace falta que sincronizar baje el día otra vez.
      await sincronizar(refrescarDespues: false);
      await refrescar();
    }
    _arrancarReintentos();
  }

  /// Reintentos en segundo plano.
  ///
  /// La tablet vive en un mesón, no en una mano: nadie está mirando si volvió el wifi. Sin
  /// esto, las marcas hechas sin señal se quedan en la cola hasta que a alguien se le ocurre
  /// tocar el botón de subir, y la copia del día envejece mientras la gente se sigue anotando.
  void _arrancarReintentos() {
    _reintentos?.cancel();
    _reintentos = Timer.periodic(const Duration(minutes: 1), (_) async {
      if (!enrolado) return;
      if (cola.isNotEmpty) await sincronizar(silencioso: true);

      // La copia se renueva más espaciada: durante el servicio la gente sigue anotándose, pero
      // bajar el día entero cada minuto es gasto sin necesidad.
      _vueltas++;
      if (_vueltas % 5 == 0 && !cargando) await refrescar(silencioso: true);
    });
  }

  @override
  void dispose() {
    _reintentos?.cancel();
    super.dispose();
  }

  Future<void> enrolar(String url, String codigo, String infoEquipo) async {
    cargando = true;
    error = null;
    notifyListeners();
    try {
      final limpia = url.trim().replaceAll(RegExp(r'/+$'), '');
      final token = await ApiClient.enrolar(
        baseUrl: limpia,
        codigo: codigo.trim().toUpperCase().replaceAll('-', ''),
        infoEquipo: infoEquipo,
      );
      await _store.guardarBaseUrl(limpia);
      await _store.guardarToken(token);
      baseUrl = limpia;
      _token = token;
      await refrescar();
    } catch (e) {
      error = _mensaje(e);
    } finally {
      cargando = false;
      notifyListeners();
    }
  }

  Future<void> cambiarResolucion(ResolucionCamara nueva) async {
    resolucion = nueva;
    await _store.guardarResolucion(nueva.name);
    notifyListeners();
  }

  Future<void> cambiarCamara(bool frontal) async {
    camaraFrontal = frontal;
    await _store.guardarCamaraFrontal(frontal);
    notifyListeners();
  }

  Future<void> cambiarOrden(OrdenLista nuevo) async {
    orden = nuevo;
    await _store.guardarOrden(nuevo.name);
    notifyListeners();
  }

  Future<void> cambiarModo(ModoMeson nuevo) async {
    modo = nuevo;
    await _store.guardarModo(nuevo.name);
    notifyListeners();
  }

  Future<void> guardarOperador(String nombre) async {
    operador = nombre.trim();
    await _store.guardarOperador(operador);
    notifyListeners();
  }

  /// Baja el día de nuevo. Si no hay red, se queda con la copia que ya tenía.
  ///
  /// [silencioso] es para los reintentos automáticos: no mueve el indicador de carga ni pinta
  /// un error en rojo. Sin eso, una tablet sin señal mostraría el aviso solo porque pasaron
  /// cinco minutos, y quien atiende aprendería a ignorarlo.
  Future<void> refrescar({bool silencioso = false}) async {
    if (!enrolado) return;
    if (!silencioso) {
      cargando = true;
      notifyListeners();
    }
    try {
      sesion = await _api.sesion();
      final bajado = await _api.dia();
      // Las marcas que aún no llegaron al servidor se vuelven a aplicar sobre la copia nueva,
      // si no el ticket reaparecería como pendiente y alguien lo serviría dos veces.
      //
      // Salvo las de una reserva que la copia nueva dice sin ticket: no se dan por servidas,
      // pero siguen en la cola y viajan en el próximo /sync. Decide el servidor: si entretanto
      // le entregaron el ticket la sirve, y si no, la rechaza, queda en su auditoría y el aviso
      // con el nombre sale por el camino de siempre (los results del sync).
      for (final m in cola) {
        final t = _buscarEn(bajado, m.ticket);
        if (t == null || t.estado == EstadoTicket.anulado) continue;
        if (t.faltaTicket && t.estado == EstadoTicket.vigente) continue;
        t.estado = EstadoTicket.servido;
        t.consumidoUtc = m.cuandoUtc;
      }
      dia = bajado;
      await _store.guardarDia(bajado);
      error = null;
      await _bajarClaves();
    } catch (e) {
      if (!silencioso) error = _mensaje(e);
    } finally {
      cargando = false;
      notifyListeners();
    }
  }

  /// Baja las claves de hoy del QR rotativo. Si falla, se queda con las que tenía (si son de hoy):
  /// no tenerlas solo importa sin señal, y ahí no se pueden bajar igual.
  Future<void> _bajarClaves() async {
    try {
      final nuevas = await _api.clavesDelDia();
      if (nuevas == null) return;
      claves = nuevas.conUsadosDe(claves);
      await _store.guardarClaves(claves!);
    } catch (_) {
      if (claves != null && claves!.fecha != _hoy) claves = null;
    }
  }

  /// Marca un ticket.
  ///
  /// En la fila manda la copia local y, si no hay señal, la marca se encola: el almuerzo ya
  /// está cocinado y detener la fila por el wifi no arregla nada.
  ///
  /// En la caja es al revés. Un vale no viene en la copia del día —no cuelga de ninguna
  /// minuta— así que sin servidor no hay forma de saber si está vigente o ya se gastó, y
  /// cobrarlo a ciegas sería entregar productos contra un ticket que quizá no existe. Sin
  /// señal, la caja cobra en efectivo.
  /// Anula una reserva desde la lista del mesón.
  ///
  /// Exige señal a propósito: a diferencia de marcar, anular no se puede encolar para
  /// después. Entre que se pide y se envía, la persona puede haber pasado por el otro equipo,
  /// y una anulación aplicada a ciegas le quita un almuerzo que ya se comió.
  Future<RespuestaAnular> anular(Ticket ticket) async {
    final credencial = ticket.token.isNotEmpty ? ticket.token : ticket.codigo;

    try {
      final r = await _api.anular(credencial, _operadorOEquipo);

      if (r.resultado == ResultadoAnular.ok || r.resultado == ResultadoAnular.yaAnulada) {
        ticket.estado = EstadoTicket.anulado;
        if (dia != null) await _store.guardarDia(dia!);
        notifyListeners();
      }

      // Si el servidor dice que ya pasó por la fila, la copia local estaba atrasada: se
      // corrige en pantalla antes de que alguien lo intente de nuevo.
      if (r.resultado == ResultadoAnular.yaServida) {
        ticket.estado = EstadoTicket.servido;
        if (dia != null) await _store.guardarDia(dia!);
        notifyListeners();
      }

      return r;
    } catch (_) {
      return const RespuestaAnular(ResultadoAnular.sinConexion);
    }
  }

  /// Cambia la opción de una reserva desde la lista del mesón.
  ///
  /// Exige señal, igual que anular: el cupo vive en el servidor y un cambio encolado podría
  /// llegar cuando la persona ya pasó o cuando la opción ya se llenó. Con el Ok, el ticket se
  /// reemplaza en la copia y las dos opciones tocadas toman el cupo que mandó el servidor.
  Future<RespuestaCambiar> cambiarOpcion(Ticket ticket, String menuItemId,
      {bool sobrecupo = false}) async {
    if (!enrolado) return const RespuestaCambiar(ResultadoCambiar.sinConexion);
    final credencial = ticket.token.isNotEmpty ? ticket.token : ticket.codigo;

    final RespuestaCambiar r;
    try {
      r = await _api.cambiarOpcion(credencial, menuItemId,
          sobrecupo: sobrecupo, operador: _operadorOEquipo);
    } catch (_) {
      return const RespuestaCambiar(ResultadoCambiar.sinConexion);
    }

    if (r.resultado == ResultadoCambiar.ok && r.ticket != null && dia != null) {
      dia!.aplicarCambio(r.ticket!, r.opciones);
      await _store.guardarDia(dia!);
      notifyListeners();
    }

    // La copia estaba atrasada: se corrige en pantalla antes de que alguien lo intente de nuevo.
    if (r.resultado == ResultadoCambiar.yaAnulada || r.resultado == ResultadoCambiar.yaServida) {
      ticket.estado = r.resultado == ResultadoCambiar.yaAnulada
          ? EstadoTicket.anulado
          : EstadoTicket.servido;
      if (dia != null) await _store.guardarDia(dia!);
      notifyListeners();
    }

    return r;
  }

  Future<RespuestaMarca> marcar(String lectura, {num? monto}) async {
    if (modo == ModoMeson.caja) {
      try {
        return await _api.marcar(lectura, _operadorOEquipo, enCaja: true, monto: monto);
      } catch (_) {
        return const RespuestaMarca(ResultadoMarca.sinConexion);
      }
    }

    final local = _buscarEn(dia, lectura);

    // Lo que ya sabemos por la copia local se responde al tiro: es el caso más común en la
    // fila y no tiene sentido esperar al servidor para decir «este ticket ya se sirvió».
    if (local != null && local.estado == EstadoTicket.anulado) {
      return RespuestaMarca(ResultadoMarca.anulado, ticket: local);
    }
    if (local != null && local.estado == EstadoTicket.servido) {
      return RespuestaMarca(ResultadoMarca.yaConsumido, ticket: local);
    }

    try {
      final r = await _api.marcar(lectura, _operadorOEquipo);
      // La espera puede durar segundos y entretanto un refresco reemplaza la copia del día: se
      // vuelve a buscar la reserva, porque el objeto de antes ya no es el que se ve en la lista.
      final actual = _buscarEn(dia, lectura) ?? local;
      // Un QR rotativo que el servidor ya dio por usado queda anotado: si después se cae la red, la
      // tablet no lo vuelve a servir.
      if (r.resultado == ResultadoMarca.ok || r.resultado == ResultadoMarca.yaConsumido) {
        await _anotarUsado(lectura);
      }
      if (r.resultado == ResultadoMarca.ok && actual != null) {
        actual.estado = EstadoTicket.servido;
        actual.consumidoUtc = r.ticket?.consumidoUtc ?? DateTime.now().toUtc();
        await _store.guardarDia(dia!);
      }
      // Ya servida (en otro equipo, en la caja o desde el panel) o anulada: la copia estaba atrasada.
      // Se corrige al tiro, para que la lista no la siga mostrando por servir y, si después se cae
      // la red, la tablet no la sirva otra vez.
      if (_corregirConElServidor(r, actual)) await _store.guardarDia(dia!);
      // El servidor dice que no tiene ticket: la copia se corrige —con la reserva que mandó el
      // servidor, si vino— para que, si después se cae la red, la tablet tampoco la sirva. No
      // depende de lo que la copia diga de su empresa: puede estar atrasada.
      if (r.resultado == ResultadoMarca.sinTicket && dia != null) {
        final delServidor = r.ticket;
        if (delServidor != null && dia!.reemplazarTicket(delServidor)) {
          delServidor.tieneTicket ??= false;
        } else if (actual != null) {
          actual.tieneTicket = false;
        }
        await _store.guardarDia(dia!);
      }
      notifyListeners();
      // Si el servidor no mandó la reserva, se muestra la de la copia del día (nombre y opción).
      return r.conReserva(_buscarEn(dia, lectura) ?? actual);
    } catch (e) {
      // Igual que arriba: la copia pudo cambiar mientras se esperaba la respuesta (hasta el
      // tiempo límite), así que se decide con lo que dice ahora.
      final actual = _buscarEn(dia, lectura) ?? local;
      // Un tiempo agotado o un 5xx pueden llegar después de que el servidor ya guardó la marca: la
      // que se encola queda anotada así (ver MarcaPendiente.puedeHaberLlegado).
      final quizasLlego = puedeHaberLlegado(e);

      // El QR rotativo se valida acá, con la clave del día que se bajó (#320).
      final rotativa = QrRotativo.leer(lectura);
      if (rotativa != null) {
        return _marcarRotativoSinSenal(lectura, rotativa, actual, puedeHaberLlegado: quizasLlego);
      }

      // Sin señal: se marca localmente y se encola. La hora que queda es esta, la real.
      if (actual == null) {
        // Se distingue el caso: si hay copia del día bajada, el problema no es la red —
        // ese ticket no está en la lista. Decir "sin conexión" haría que el mesón deje
        // pasar a alguien pensando que es culpa del wifi.
        return RespuestaMarca(
            dia == null ? ResultadoMarca.sinConexion : ResultadoMarca.fueraDeLaCopia);
      }
      if (actual.estado == EstadoTicket.anulado) {
        return RespuestaMarca(ResultadoMarca.anulado, ticket: actual);
      }
      if (actual.estado == EstadoTicket.servido) {
        return RespuestaMarca(ResultadoMarca.yaConsumido, ticket: actual);
      }

      // Reserva que la copia sabe sin ticket (el servidor solo manda tieneTicket = false a
      // quien lo necesita): con señal respondería «Anotado, pero sin ticket» y no se le
      // serviría. Sin señal pasa lo mismo: ni se marca ni se encola. Con tieneTicket nulo
      // (no lo necesita, o servidor anterior) se sirve como siempre.
      if (actual.faltaTicket) {
        return RespuestaMarca(ResultadoMarca.sinTicket, ticket: actual);
      }

      actual.estado = EstadoTicket.servido;
      actual.consumidoUtc = DateTime.now().toUtc();
      cola = [
        ...cola,
        MarcaPendiente(
          ticket: actual.token.isNotEmpty ? actual.token : actual.codigo,
          operador: _operadorOEquipo,
          cuandoUtc: actual.consumidoUtc!,
          puedeHaberLlegado: quizasLlego,
        ),
      ];
      await _store.guardarDia(dia!);
      await _store.guardarCola(cola);
      notifyListeners();
      return RespuestaMarca(ResultadoMarca.ok, ticket: actual);
    }
  }

  /// Un QR rotativo sin señal. Se busca el ticket en las claves del día, se arma su secreto con la clave
  /// de su empresa y se valida con la hora corregida de la tablet (±1 paso). Si está bien, se sirve y
  /// la marca se encola con el texto tal cual se leyó y la hora de la lectura: al sincronizar, el
  /// servidor lo vuelve a juzgar con esa hora, y si otro equipo lo cobró primero queda registrado
  /// como doble cobro (gana el primero).
  Future<RespuestaMarca> _marcarRotativoSinSenal(
      String lectura, LecturaRotativa rotativa, Ticket? local, {bool puedeHaberLlegado = false}) async {
    final c = claves;
    if (c == null || c.fecha != _hoy) {
      return RespuestaMarca(dia == null ? ResultadoMarca.sinConexion : ResultadoMarca.fueraDeLaCopia);
    }
    final t = c.ticket(rotativa.codigo);
    if (t == null) return const RespuestaMarca(ResultadoMarca.fueraDeLaCopia);
    final clave = c.claveDe(t.empresaId);
    if (clave == null) return RespuestaMarca(ResultadoMarca.qrNoValido, persona: t.persona);

    final ahora = _ahoraUtc;
    final secreto = QrRotativo.secretoDelTicket(clave, t.valeId, t.dinerId);
    switch (QrRotativo.validar(rotativa, secreto, ahora, ventana: c.ventana)) {
      case Veredicto.vencido:
        return RespuestaMarca(ResultadoMarca.qrVencido, ticket: local, persona: t.persona);
      case Veredicto.noValido:
        return RespuestaMarca(ResultadoMarca.qrNoValido, persona: t.persona);
      case Veredicto.valido:
        break;
    }

    if (c.usados.contains(t.valeId)) {
      return RespuestaMarca(ResultadoMarca.yaConsumido, ticket: local, persona: t.persona);
    }

    c.usados.add(t.valeId);
    await _store.guardarClaves(c);
    if (local != null) {
      local.estado = EstadoTicket.servido;
      local.consumidoUtc = ahora;
      await _store.guardarDia(dia!);
    }
    cola = [
      ...cola,
      MarcaPendiente(
          ticket: lectura.trim(),
          operador: _operadorOEquipo,
          cuandoUtc: ahora,
          puedeHaberLlegado: puedeHaberLlegado),
    ];
    await _store.guardarCola(cola);
    notifyListeners();
    return RespuestaMarca(ResultadoMarca.ok, ticket: local, persona: t.persona);
  }

  /// Corrige la copia con un «ya servida» o «anulada» del servidor. Devuelve si cambió algo.
  ///
  /// Se busca la reserva que mandó el servidor, por su id. Si no la mandó, solo un «ya servida» se
  /// aplica a la de la copia: un «anulado» sin reserva es de un ticket suelto anulado y no dice nada
  /// de la reserva que la copia asocia a ese QR.
  bool _corregirConElServidor(RespuestaMarca r, Ticket? actual) {
    final dia = this.dia;
    if (dia == null) return false;
    if (r.resultado != ResultadoMarca.yaConsumido && r.resultado != ResultadoMarca.anulado) return false;
    final delServidor = r.ticket;
    Ticket? enCopia;
    if (delServidor != null) {
      for (final t in dia.tickets) {
        if (t.id == delServidor.id) enCopia = t;
      }
    } else if (r.resultado == ResultadoMarca.yaConsumido) {
      enCopia = actual;
    }
    if (enCopia == null) return false;

    if (r.resultado == ResultadoMarca.anulado) {
      if (enCopia.estado == EstadoTicket.anulado) return false;
      enCopia.estado = EstadoTicket.anulado;
      enCopia.consumidoUtc = null;
      return true;
    }
    final hora = delServidor?.consumidoUtc ?? enCopia.consumidoUtc ?? DateTime.now().toUtc();
    if (enCopia.estado == EstadoTicket.servido && enCopia.consumidoUtc == hora) return false;
    enCopia.estado = EstadoTicket.servido;
    enCopia.consumidoUtc = hora;
    return true;
  }

  Future<void> _anotarUsado(String lectura) async {
    final c = claves;
    final rotativa = QrRotativo.leer(lectura);
    if (c == null || rotativa == null) return;
    final t = c.ticket(rotativa.codigo);
    if (t == null || !c.usados.add(t.valeId)) return;
    await _store.guardarClaves(c);
  }

  /// Manda al servidor lo que se marcó sin señal.
  ///
  /// La cola se vacía solo si el servidor respondió: si no hay red, se queda entera para el
  /// siguiente intento. Lo que el servidor rechazó también se saca —reintentarlo daría el
  /// mismo rechazo para siempre— pero se informa, porque alguien tiene que saber que ese
  /// almuerzo no quedó registrado.
  /// Anota a alguien en el mesón. Sin señal no se puede: el cupo vive en el servidor y
  /// anotar a ciegas dos veces la misma ración es cocinar de menos.
  Future<RespuestaAnotar> anotar({
    required String menuItemId,
    required String nombre,
    String? empresaId,
    String? otraEmpresa,
    String? correo,
    bool paraLlevar = false,
    bool sobrecupo = false,
  }) async {
    if (!enrolado) return const RespuestaAnotar(ResultadoAnotar.sinConexion);
    try {
      final r = await _api.anotar(
        menuItemId: menuItemId,
        nombre: nombre,
        empresaId: empresaId,
        otraEmpresa: otraEmpresa,
        correo: correo,
        paraLlevar: paraLlevar,
        sobrecupo: sobrecupo,
        operador: _operadorOEquipo,
      );
      if (r.resultado == ResultadoAnotar.ok) await refrescar(silencioso: true);
      return r;
    } catch (_) {
      return const RespuestaAnotar(ResultadoAnotar.sinConexion);
    }
  }

  /// [refrescarDespues]: con lo que entró, baja el día de nuevo para quedar igual que el
  /// servidor (lo que se marcó en otros equipos, las anulaciones, quién tiene ticket).
  ///
  /// Una sola a la vez: si el temporizador y el botón llaman juntos, el segundo no manda nada y
  /// espera la respuesta del primero. Dos envíos de la misma cola daban dos veces cada rechazo.
  Future<({int aplicadas, int rechazadas})> sincronizar(
      {bool silencioso = false, bool refrescarDespues = true}) {
    final enCurso = _sincronizando;
    if (enCurso != null) return enCurso;
    final esta = _sincronizar(silencioso: silencioso, refrescarDespues: refrescarDespues);
    _sincronizando = esta;
    return esta.whenComplete(() => _sincronizando = null);
  }

  Future<({int aplicadas, int rechazadas})>? _sincronizando;

  Future<({int aplicadas, int rechazadas})> _sincronizar(
      {required bool silencioso, required bool refrescarDespues}) async {
    if (!enrolado || cola.isEmpty) return (aplicadas: 0, rechazadas: 0);

    // Antes de mandarlas quedan anotadas como «pueden haber llegado»: si la respuesta no vuelve o
    // la app se cierra esperándola, el próximo envío sabrá que este pudo haber entrado. Se recuerda
    // cuáles ya lo estaban, que es lo que distingue un reenvío (ver ResultadoDeSincronia.valeYaUsado).
    final antes = cola;
    final yaHabianSalido = [for (final m in antes) m.puedeHaberLlegado];
    cola = [for (final m in antes) m.comoEnviada()];
    // Se mandan las que hay ahora. Lo que se marque mientras se espera la respuesta queda en la
    // cola para la próxima vuelta: vaciarla entera lo perdería.
    final enviadas = List<MarcaPendiente>.of(cola);
    final ({int aplicadas, List<ResultadoDeSincronia> resultados}) respuesta;
    try {
      await _store.guardarCola(cola);
      respuesta = await _api.sincronizar(enviadas);
    } catch (e) {
      // Sin red, 500 o tiempo agotado: la cola queda entera para el siguiente intento. Si es seguro
      // que no salió del equipo, las que se anotaron recién vuelven a como estaban.
      if (!puedeHaberLlegado(e)) {
        cola = [
          for (final m in cola)
            if (enviadas.indexWhere((x) => identical(x, m)) case final i when i >= 0 && !yaHabianSalido[i])
              antes[i]
            else
              m,
        ];
        await _store.guardarCola(cola);
      }
      if (!silencioso) error = _mensaje(e);
      notifyListeners();
      return (aplicadas: 0, rechazadas: 0);
    }

    final nuevos = <MarcaRechazada>[];
    for (final r in respuesta.resultados) {
      final t = _buscarEn(dia, r.ticket);
      final i = enviadas.lastIndexWhere((m) => m.ticket == r.ticket);
      final marca = i < 0 ? null : enviadas[i];
      if (r.aceptada) {
        // Un ticket suelto cobrado no es una reserva servida: la copia la arregla el refresco.
        if (r.estado != 'ValeCobrado' && t != null && t.estado != EstadoTicket.anulado) {
          t.estado = EstadoTicket.servido;
        }
        continue;
      }

      // «ValeYaUsado» de una marca que ya había salido antes sin respuesta: puede ser ella misma,
      // que el servidor guardó la primera vez. No hay cómo saberlo (la respuesta no trae la hora
      // del cobro), así que se muestra igual —esconderlo taparía un doble cobro real— pero como
      // «por confirmar», y la copia no se toca. Una marca que nunca había salido no puede haberse
      // cobrado a sí misma: ese sí es un rechazo.
      final porConfirmar = r.valeYaUsado && i >= 0 && yaHabianSalido[i];
      final resultado = ApiClient.interpretar(r.estado);
      nuevos.add(MarcaRechazada(
        persona: r.persona ?? t?.persona ?? (t?.codigoLegible ?? 'Ticket sin nombre'),
        opcion: r.opcion ?? t?.opcion,
        motivo: porConfirmar ? motivoValeQuizasYaCobrado : motivoDeRechazo(resultado),
        cuandoUtc: marca?.cuandoUtc,
        porConfirmar: porConfirmar,
      ));
      // La copia se corrige con lo que dijo el servidor: esa marca no quedó.
      if (t != null && !porConfirmar) {
        if (resultado == ResultadoMarca.sinTicket) t.tieneTicket = false;
        if (resultado == ResultadoMarca.anulado) {
          t.estado = EstadoTicket.anulado;
        } else if (t.estado == EstadoTicket.servido) {
          t.estado = EstadoTicket.vigente;
          t.consumidoUtc = null;
        }
      }
    }

    // Primero el aviso y después se sacan las marcas de la cola: si la app muere entre medio, las
    // marcas siguen en la cola, se reenvían y el rechazo repetido no se duplica (mismaQue). Al
    // revés, se perdía el aviso de ese lote.
    if (nuevos.isNotEmpty) {
      final sinRepetir = [
        for (final n in nuevos)
          if (!rechazos.any((r) => r.mismaQue(n))) n,
      ];
      rechazos = [...rechazos, ...sinRepetir];
      await _store.guardarRechazos(rechazos);
    }
    if (dia != null) await _store.guardarDia(dia!);
    cola = cola.where((m) => !enviadas.contains(m)).toList();
    await _store.guardarCola(cola);
    error = null;
    notifyListeners();

    if (refrescarDespues) await refrescar(silencioso: true);

    final rechazadas = nuevos.length;
    final aceptadas = respuesta.resultados.isEmpty
        ? respuesta.aplicadas
        : respuesta.resultados.length - rechazadas;
    return (aplicadas: aceptadas, rechazadas: rechazadas);
  }

  /// Quien atiende leyó los rechazos y los cierra.
  Future<void> descartarRechazos() async {
    rechazos = [];
    await _store.guardarRechazos(rechazos);
    notifyListeners();
  }

  Future<void> desenrolar() async {
    await _store.olvidarTodo();
    _token = null;
    dia = null;
    cola = [];
    rechazos = [];
    claves = null;
    sesion = null;
    notifyListeners();
  }

  /// Hora en que se bajó la copia con la que se está trabajando.
  String get horaDeLaCopia {
    final b = dia?.bajadoUtc.toLocal();
    if (b == null) return '—';
    return '${b.hour.toString().padLeft(2, '0')}:${b.minute.toString().padLeft(2, '0')}';
  }

  String get _operadorOEquipo => operador.isNotEmpty ? operador : (sesion?.deviceName ?? 'mesón');

  /// Busca el ticket por token, por código o por la URL completa que trae el QR.
  Ticket? _buscarEn(DiaDeTrabajo? dia, String lectura) {
    if (dia == null) return null;

    // QR rotativo: el ticket se busca por su código en las claves del día, y si tiene reserva, es
    // esa la que se sirve (#320).
    final rotativa = QrRotativo.leer(lectura);
    if (rotativa != null) {
      final reserva = claves?.ticket(rotativa.codigo)?.bookingId;
      if (reserva == null) return null;
      for (final t in dia.tickets) {
        if (t.id == reserva) return t;
      }
      return null;
    }

    var texto = lectura.trim();
    if (texto.contains('/')) texto = texto.substring(texto.lastIndexOf('/') + 1);
    final codigo = texto.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

    for (final t in dia.tickets) {
      if (t.token == texto || t.codigo == codigo) return t;
    }
    return null;
  }

  static String _mensaje(Object e) {
    final texto = e.toString().replaceFirst('Exception: ', '');
    if (texto.contains('SocketException') || texto.contains('TimeoutException')) {
      return 'Sin conexión con el servidor.';
    }
    return texto;
  }
}

/// Cómo se le cuenta al mesón lo que pasó al subir la cola.
String mensajeDeSincronia(({int aplicadas, int rechazadas}) r) {
  if (r.aplicadas == 0 && r.rechazadas == 0) return 'Sigue sin conexión';
  if (r.rechazadas == 0) return '${r.aplicadas} marca(s) enviadas';
  if (r.aplicadas == 0) {
    return 'El servidor rechazó ${r.rechazadas} marca(s): revísalas en el panel';
  }
  return '${r.aplicadas} enviadas · ${r.rechazadas} rechazadas, revísalas en el panel';
}
