/// Modelos que viajan entre la app y el servidor. Son de solo lectura: la app no inventa
/// datos, solo refleja lo que bajó y encola lo que marcó.
library;

class Sesion {
  const Sesion({required this.deviceName, required this.unitName});

  final String deviceName;
  final String unitName;

  factory Sesion.desdeJson(Map<String, dynamic> json) {
    final d = json['device'] as Map<String, dynamic>;
    return Sesion(
      deviceName: d['name'] as String? ?? '',
      unitName: d['unitName'] as String? ?? '',
    );
  }
}

class OpcionMenu {
  const OpcionMenu({
    required this.id,
    required this.nombre,
    required this.cupo,
    required this.tomados,
  });

  final String id;
  final String nombre;
  final int cupo;
  final int tomados;

  factory OpcionMenu.desdeJson(Map<String, dynamic> j) => OpcionMenu(
        id: j['id'] as String,
        nombre: j['name'] as String? ?? '',
        cupo: (j['quota'] as num?)?.toInt() ?? 0,
        tomados: (j['reserved'] as num?)?.toInt() ?? 0,
      );
}

/// Estado de un ticket. 'servido' incluye lo marcado localmente sin señal.
///
/// «No cancelado» lo pone el cierre del día sobre quien reservó, no anuló dentro de plazo y
/// no pasó por el mesón: hasta ese momento era un pendiente legítimo, después ya no va a
/// llegar. Se cobra igual, porque la ración se cocinó.
enum EstadoTicket { vigente, servido, anulado, noCancelado }

/// Se aceptan los dos nombres: el servidor puede estar en una versión anterior a la que
/// renombró el estado, y una tablet que no entienda la palabra mostraría como pendiente a
/// alguien que ya no va a llegar.
EstadoTicket _estadoDesde(String? texto) => switch (texto) {
      'servido' => EstadoTicket.servido,
      'anulado' => EstadoTicket.anulado,
      'no_cancelado' || 'no_servido' => EstadoTicket.noCancelado,
      _ => EstadoTicket.vigente,
    };

class Ticket {
  Ticket({
    required this.id,
    required this.codigo,
    required this.token,
    required this.persona,
    required this.area,
    required this.empresa,
    required this.acreditada,
    required this.opcion,
    this.opcionId,
    required this.estado,
    required this.consumidoUtc,
    required this.comentario,
    this.anuladoUtc,
    this.paraLlevar = false,
    this.creadoUtc,
    this.tieneTicket,
  });

  final String id;
  final String codigo;
  final String token;
  final String persona;
  final String? area;
  final String? empresa;

  /// Viene de una empresa acreditada. Aparece en la lista como cualquier otra reserva y se
  /// marca con el mismo toque (Nicolás, 15-12-2026: lo que importa es el recuento de tickets).
  final bool acreditada;

  /// La reserva tiene un ticket amarrado (`tieneTicket` de /api/line/today). Importa en las
  /// acreditadas: sin ticket el servidor responde «Anotado, pero sin ticket» y no se le sirve.
  /// Nulo = el servidor no lo manda (versión anterior) o vino con un tipo inesperado: no se
  /// sabe, y la app se porta como antes.
  ///
  /// No es final: si al marcar el servidor responde SinTicket, la copia se corrige al tiro.
  bool? tieneTicket;

  final String opcion;

  /// El id de la opción (MenuItemId), que /today ya manda. Sirve para reconocer la opción actual al cambiarla aunque
  /// haya dos con el mismo nombre. Puede faltar en un día guardado antes de esta versión: entonces se compara el nombre.
  final String? opcionId;
  EstadoTicket estado;
  DateTime? consumidoUtc;
  final String? comentario;

  /// Cuándo se anuló, si se anuló. El mesón necesita la hora para responderle a quien dice
  /// que no anuló nada.
  final DateTime? anuladoUtc;

  /// Se lo lleva: va en envase y no ocupa mesa. Hay que saberlo ANTES de servir en loza.
  final bool paraLlevar;

  /// Cuándo se anotó. Con esto se ordena por orden de llegada a quien todavía no ha pasado:
  /// sin una hora que mirar, «cronológico» le quedaba igual que «alfabético».
  final DateTime? creadoUtc;

  /// Código en el formato en que se lee y se dicta: dos grupos de tres.
  String get codigoLegible =>
      codigo.length == 6 ? '${codigo.substring(0, 3)}-${codigo.substring(3)}' : codigo;

  factory Ticket.desdeJson(Map<String, dynamic> j) => Ticket(
        id: j['id'] as String,
        codigo: j['code'] as String? ?? '',
        token: j['token'] as String? ?? '',
        persona: j['personName'] as String? ?? '',
        area: j['area'] as String?,
        empresa: j['clientName'] as String?,
        acreditada: j['selfManaged'] as bool? ?? false,
        opcion: j['optionName'] as String? ?? '',
        opcionId: j['menuItemId'] as String?,
        estado: _estadoDesde(j['state'] as String?),
        creadoUtc: DateTime.tryParse(j['createdUtc'] as String? ?? '')?.toUtc(),
        consumidoUtc: j['consumedUtc'] == null
            ? null
            : DateTime.tryParse(j['consumedUtc'] as String)?.toUtc(),
        comentario: j['comment'] as String?,
        anuladoUtc: j['cancelledUtc'] == null
            ? null
            : DateTime.tryParse(j['cancelledUtc'] as String)?.toUtc(),
        paraLlevar: j['paraLlevar'] as bool? ?? false,
        tieneTicket: j['tieneTicket'] is bool ? j['tieneTicket'] as bool : null,
      );

  Map<String, dynamic> aJson() => {
        'id': id,
        'code': codigo,
        'token': token,
        'personName': persona,
        'area': area,
        'clientName': empresa,
        'selfManaged': acreditada,
        'optionName': opcion,
        'menuItemId': opcionId,
        'state': estado == EstadoTicket.noCancelado ? 'no_cancelado' : estado.name,
        'createdUtc': creadoUtc?.toIso8601String(),
        'consumedUtc': consumidoUtc?.toIso8601String(),
        'comment': comentario,
        'cancelledUtc': anuladoUtc?.toIso8601String(),
        'paraLlevar': paraLlevar,
        'tieneTicket': tieneTicket,
      };

  /// Necesita ticket y no lo tiene: el servidor no la sirve, así que sin señal tampoco. El
  /// servidor manda tieneTicket (true/false) solo a quien lo necesita y nulo al resto, así que
  /// basta con mirar el campo, sin depender de lo que la copia diga de su empresa.
  bool get faltaTicket => tieneTicket == false;
}

/// Una empresa elegible al anotar a alguien en el mesón.
class EmpresaDelDia {
  const EmpresaDelDia({required this.id, required this.nombre});

  final String id;
  final String nombre;

  factory EmpresaDelDia.desdeJson(Map<String, dynamic> j) =>
      EmpresaDelDia(id: j['id'] as String, nombre: j['name'] as String? ?? '');

  Map<String, dynamic> aJson() => {'id': id, 'name': nombre};
}

/// Cómo salió anotar a alguien desde el mesón.
enum ResultadoAnotar { ok, sinCupo, cerrada, error, sinConexion }

/// Cómo terminó una anulación pedida desde el mesón.
enum ResultadoAnular {
  ok,
  /// Ya estaba anulada: no es un error, alguien se adelantó.
  yaAnulada,
  /// Ya pasó por la fila. Eso no se anula: el plato salió de la cocina.
  yaServida,
  /// No es de hoy ni de este casino.
  noEncontrada,
  /// El día ya está cerrado.
  diaCerrado,
  error,
  sinConexion,
}

class RespuestaAnular {
  const RespuestaAnular(this.resultado, {this.mensaje});

  final ResultadoAnular resultado;
  final String? mensaje;
}

class RespuestaAnotar {
  const RespuestaAnotar(this.resultado, {this.codigo, this.sobrecupo = false, this.mensaje});

  final ResultadoAnotar resultado;
  final String? codigo;
  final bool sobrecupo;
  final String? mensaje;
}

/// Cómo terminó un cambio de opción pedido desde el mesón.
enum ResultadoCambiar {
  ok,
  /// La opción nueva está llena. Si [RespuestaCambiar.sobrecupoPosible], el mesón puede
  /// cambiar igual sumando una ración; si no —el cupo lo pone Bsale—, no hay sobrecupo.
  sinCupo,
  /// No es de hoy ni de este casino.
  noEncontrada,
  yaAnulada,
  /// Ya pasó por la fila: el plato salió, ya no se cambia.
  yaServida,
  /// Se cobró en la caja: el cambio se hace allá.
  cobrada,
  diaCerrado,
  /// La opción elegida es de otra minuta.
  otraMinuta,
  /// Ya tenía esa opción.
  mismaOpcion,
  error,
  sinConexion,
}

/// Lo que responde el servidor al cambiar de opción.
///
/// En Ok trae el ticket con la forma de /today y las dos opciones tocadas —la que deja y la
/// nueva— con su cupo y reservados al día, para corregir la copia sin bajar el día entero.
class RespuestaCambiar {
  const RespuestaCambiar(
    this.resultado, {
    this.mensaje,
    this.sobrecupoPosible = false,
    this.sobrecupo = false,
    this.ticket,
    this.opciones = const [],
    this.opcionNueva,
  });

  final ResultadoCambiar resultado;
  final String? mensaje;

  /// Sin cupo, pero el mesón puede cambiar igual en sobrecupo.
  final bool sobrecupoPosible;

  /// El cambio quedó en sobrecupo.
  final bool sobrecupo;
  final Ticket? ticket;
  final List<OpcionMenu> opciones;

  /// Nombre de la opción a la que quedó cambiado.
  final String? opcionNueva;

  factory RespuestaCambiar.desdeJson(Map<String, dynamic> j) {
    final estado = j['status'] as String?;
    final mensaje = (j['mensaje'] ?? j['error']) as String?;
    if (estado == 'Ok') {
      final t = j['ticket'] == null ? null : Ticket.desdeJson(j['ticket'] as Map<String, dynamic>);
      final opcion = j['opcion'] as Map<String, dynamic>?;
      return RespuestaCambiar(
        ResultadoCambiar.ok,
        mensaje: mensaje,
        sobrecupo: j['sobrecupo'] as bool? ?? false,
        ticket: t,
        opciones: ((j['opciones'] as List?) ?? [])
            .map((o) => OpcionMenu.desdeJson(o as Map<String, dynamic>))
            .toList(),
        opcionNueva: opcion?['nombre'] as String? ?? t?.opcion,
      );
    }
    return RespuestaCambiar(
      switch (estado) {
        'SinCupo' => ResultadoCambiar.sinCupo,
        'NotFound' => ResultadoCambiar.noEncontrada,
        'Cancelled' => ResultadoCambiar.yaAnulada,
        'AlreadyConsumed' => ResultadoCambiar.yaServida,
        'Cobrada' => ResultadoCambiar.cobrada,
        'MenuClosed' => ResultadoCambiar.diaCerrado,
        'OtraMinuta' => ResultadoCambiar.otraMinuta,
        'MismaOpcion' => ResultadoCambiar.mismaOpcion,
        _ => ResultadoCambiar.error,
      },
      mensaje: mensaje,
      sobrecupoPosible: j['sobrecupoPosible'] as bool? ?? false,
    );
  }
}

/// Cuántas raciones le quedan a una opción. Nunca negativo: con sobrecupo los reservados
/// pasan el cupo, y «quedan -2» en el mesón no le dice nada a nadie.
int quedanDe(OpcionMenu o) => o.cupo - o.tomados < 0 ? 0 : o.cupo - o.tomados;

/// En Makki los platos se nombran por su número: «hoy la 1 es cazuela». El número es la
/// POSICIÓN en la minuta —la que fijó el administrador— y no un dato aparte, para que no
/// existan dos «opción 2» ni una lista que salte de la 1 a la 3.
extension NumeroDeOpcion on DiaDeTrabajo {
  /// «Opción 2» para esa opción, o vacío si no es del día.
  String etiquetaDeOpcion(String opcionId) {
    final n = opciones.indexWhere((o) => o.id == opcionId);
    return n < 0 ? '' : 'Opción ${n + 1}';
  }

  /// Lo mismo buscando por nombre: los tickets traen el nombre del plato, no su id.
  String etiquetaPorNombre(String nombre) {
    final n = numeroDeOpcionPorNombre(nombre);
    return n == 0 ? '' : 'Opción $n';
  }

  /// El número de la opción —1, 2, 3— según su lugar en la minuta. Cero si no es de este día.
  int numeroDeOpcionPorNombre(String nombre) =>
      opciones.indexWhere((o) => o.nombre == nombre) + 1;
}

class DiaDeTrabajo {
  DiaDeTrabajo({
    required this.fecha,
    required this.unidad,
    required this.estado,
    required this.nota,
    required this.opciones,
    required this.tickets,
    required this.bajadoUtc,
    this.empresas = const [],
    this.diaCerrado = false,
  });

  final String fecha;
  final String unidad;
  final String estado;
  final String? nota;
  final List<OpcionMenu> opciones;
  final List<Ticket> tickets;

  /// Las empresas que se pueden elegir al anotar a alguien. Vienen en la descarga del día
  /// para poder anotar aunque se caiga el wifi.
  final List<EmpresaDelDia> empresas;

  /// El día está cerrado: terminó el servicio y ya no se anota a nadie desde el mesón. No es
  /// lo mismo que las inscripciones cerradas, con las que el mesón sí sigue anotando.
  final bool diaCerrado;

  /// Cuándo se bajó esta copia: la app avisa si está vieja.
  final DateTime bajadoUtc;

  /// Pone en su lugar la versión de una reserva que mandó el servidor. Devuelve false si esa
  /// reserva no está en la copia (no se agrega: podría no ser de este día).
  bool reemplazarTicket(Ticket nuevo) {
    final i = tickets.indexWhere((t) => t.id == nuevo.id);
    if (i < 0) return false;
    tickets[i] = nuevo;
    return true;
  }

  /// Aplica un cambio de opción confirmado por el servidor: el ticket se reemplaza en su
  /// lugar —así no salta de posición en la lista— y las opciones tocadas toman el cupo y los
  /// reservados que mandó el servidor, sin perder el orden de la minuta.
  void aplicarCambio(Ticket nuevo, List<OpcionMenu> tocadas) {
    final i = tickets.indexWhere((t) => t.id == nuevo.id);
    if (i >= 0) {
      tickets[i] = nuevo;
    } else {
      tickets.add(nuevo);
    }
    for (final o in tocadas) {
      final j = opciones.indexWhere((x) => x.id == o.id);
      if (j < 0) continue;
      opciones[j] = OpcionMenu(
        id: o.id,
        nombre: o.nombre.isNotEmpty ? o.nombre : opciones[j].nombre,
        cupo: o.cupo,
        tomados: o.tomados,
      );
    }
  }

  int get emitidos => tickets.where((t) => t.estado != EstadoTicket.anulado).length;
  int get servidos => tickets.where((t) => t.estado == EstadoTicket.servido).length;
  int get porServir => emitidos - servidos;

  factory DiaDeTrabajo.desdeJson(Map<String, dynamic> j) => DiaDeTrabajo(
        fecha: j['date'] as String? ?? '',
        unidad: j['unitName'] as String? ?? '',
        estado: j['status'] as String? ?? '',
        nota: j['notes'] as String?,
        opciones: ((j['options'] as List?) ?? [])
            .map((o) => OpcionMenu.desdeJson(o as Map<String, dynamic>))
            .toList(),
        tickets: ((j['tickets'] as List?) ?? [])
            .map((t) => Ticket.desdeJson(t as Map<String, dynamic>))
            .toList(),
        bajadoUtc: DateTime.now().toUtc(),
        empresas: ((j['clients'] as List?) ?? [])
            .map((c) => EmpresaDelDia.desdeJson(c as Map<String, dynamic>))
            .toList(),
        diaCerrado: j['diaCerrado'] as bool? ?? false,
      );

  Map<String, dynamic> aJson() => {
        'date': fecha,
        'unitName': unidad,
        'status': estado,
        'notes': nota,
        'options': opciones
            .map((o) => {'id': o.id, 'name': o.nombre, 'quota': o.cupo, 'reserved': o.tomados})
            .toList(),
        'tickets': tickets.map((t) => t.aJson()).toList(),
        'clients': empresas.map((c) => c.aJson()).toList(),
        'diaCerrado': diaCerrado,
        'cachedAt': bajadoUtc.toIso8601String(),
      };
}

/// Marca hecha en el mesón que todavía no llega al servidor.
class MarcaPendiente {
  const MarcaPendiente({
    required this.ticket,
    required this.operador,
    required this.cuandoUtc,
    this.puedeHaberLlegado = false,
  });

  final String ticket;
  final String operador;
  final DateTime cuandoUtc;

  /// Esta marca (o el /consume con señal que falló justo antes de encolarla) ya salió hacia el
  /// servidor una vez y no se supo la respuesta: un tiempo agotado, una conexión cortada a medias,
  /// un 5xx o la app cerrada mientras esperaba. Puede que el servidor la haya guardado.
  ///
  /// Importa para el ticket suelto con QR rotativo: si el servidor ya lo cobró con ESTA marca, al
  /// reenviarla contesta «ValeYaUsado», igual que si lo hubiera cobrado otro equipo, y la respuesta
  /// no trae con qué distinguirlo (ver [ResultadoDeSincronia.valeYaUsado]).
  ///
  /// Solo vive en el equipo: no viaja en el /sync.
  final bool puedeHaberLlegado;

  MarcaPendiente comoEnviada() => puedeHaberLlegado
      ? this
      : MarcaPendiente(ticket: ticket, operador: operador, cuandoUtc: cuandoUtc, puedeHaberLlegado: true);

  /// Lo que viaja al servidor en el /sync: el mismo contrato de siempre.
  Map<String, dynamic> aJson() => {
        'ticket': ticket,
        'operator': operador,
        'atUtc': cuandoUtc.toIso8601String(),
      };

  /// Lo que se guarda en el equipo: lo de [aJson] más lo que solo le sirve a la tablet.
  Map<String, dynamic> aJsonGuardado() => {
        ...aJson(),
        if (puedeHaberLlegado) 'puedeHaberLlegado': true,
      };

  factory MarcaPendiente.desdeJson(Map<String, dynamic> j) => MarcaPendiente(
        ticket: j['ticket'] as String,
        operador: j['operator'] as String? ?? '',
        cuandoUtc: DateTime.parse(j['atUtc'] as String).toUtc(),
        puedeHaberLlegado: j['puedeHaberLlegado'] == true,
      );
}

/// Lo que contestó el servidor por cada marca de la cola al sincronizar (`results` de
/// /api/line/sync).
class ResultadoDeSincronia {
  const ResultadoDeSincronia({required this.ticket, required this.estado, this.persona, this.opcion});

  /// La lectura tal como se encoló (token, código o QR rotativo).
  final String ticket;

  /// El status del servidor: Ok, AlreadyConsumed, SinTicket, Cancelled…
  final String estado;
  final String? persona;
  final String? opcion;

  /// Entró, o ya estaba servida (otra tablet se adelantó): en ambos casos la persona quedó
  /// registrada como servida. «ValeCobrado» es el Ok de un ticket suelto (sin reserva) que se
  /// cobró en la fila: con el QR rotativo sin señal es la respuesta normal, no un rechazo.
  bool get aceptada => estado == 'Ok' || estado == 'AlreadyConsumed' || estado == 'ValeCobrado';

  /// El ticket suelto ya figuraba cobrado. Puede ser un rechazo de verdad (lo cobró otro equipo o
  /// la caja antes: doble cobro) o esta misma marca reenviada después de un intento sin respuesta.
  /// El servidor no manda la hora del cobro, así que eso lo decide quien sincroniza con
  /// [MarcaPendiente.puedeHaberLlegado].
  bool get valeYaUsado => estado == 'ValeYaUsado';

  factory ResultadoDeSincronia.desdeJson(Map<String, dynamic> j) => ResultadoDeSincronia(
        ticket: j['ticket'] is String ? j['ticket'] as String : '',
        estado: j['status'] is String ? j['status'] as String : '',
        persona: _textoONulo(j['persona']),
        opcion: _textoONulo(j['opcion']),
      );
}

/// Una marca hecha sin señal que el servidor no aceptó al sincronizar. Se guarda en el equipo y
/// se muestra hasta que alguien la lee y la cierra: esa persona comió y no quedó registrada.
///
/// No guarda la lectura (token o QR) de la marca: en pantalla no se usa y en el disco de la tablet
/// no hace falta. Basta el nombre, la opción, el motivo y la hora.
class MarcaRechazada {
  const MarcaRechazada({
    required this.persona,
    required this.motivo,
    this.opcion,
    this.cuandoUtc,
    this.porConfirmar = false,
  });

  final String persona;
  final String? opcion;

  /// Por qué la rechazó, en palabras del mesón.
  final String motivo;

  /// Cuándo se marcó en la tablet.
  final DateTime? cuandoUtc;

  /// No es seguro que sea un rechazo: el ticket ya figuraba cobrado y puede haber sido esta misma
  /// marca, que se mandó antes sin respuesta. Se muestra igual —esconderlo taparía un doble cobro
  /// de verdad— pero se dice que hay que confirmarlo en el panel.
  final bool porConfirmar;

  /// La misma marca rechazada dos veces (la app se cerró entre guardar el aviso y sacar la marca de
  /// la cola, y se reenvió) no se repite en el aviso.
  bool mismaQue(MarcaRechazada otra) =>
      cuandoUtc != null && cuandoUtc == otra.cuandoUtc && persona == otra.persona;

  Map<String, dynamic> aJson() => {
        'persona': persona,
        'opcion': opcion,
        'motivo': motivo,
        'atUtc': cuandoUtc?.toIso8601String(),
        if (porConfirmar) 'porConfirmar': true,
      };

  /// Tolera lo guardado por la versión anterior (que traía además `ticket`, que acá se ignora).
  factory MarcaRechazada.desdeJson(Map<String, dynamic> j) => MarcaRechazada(
        persona: j['persona'] as String? ?? '',
        opcion: j['opcion'] as String?,
        motivo: j['motivo'] as String? ?? '',
        cuandoUtc: DateTime.tryParse(j['atUtc'] as String? ?? '')?.toUtc(),
        porConfirmar: j['porConfirmar'] == true,
      );
}

/// Motivo de un ticket suelto que ya figuraba cobrado cuando la marca pudo haber sido esta misma
/// (ver [MarcaRechazada.porConfirmar]).
const motivoValeQuizasYaCobrado =
    'Ya figuraba cobrado: puede ser esta misma marca, que se envió antes sin respuesta. '
    'Confírmalo en el panel';

/// Por qué no se aceptó una marca, en una frase para el mesón.
String motivoDeRechazo(ResultadoMarca r) => switch (r) {
      ResultadoMarca.sinTicket => 'Sin ticket: su empresa no se lo entrega',
      ResultadoMarca.anulado => 'La reserva estaba anulada',
      ResultadoMarca.desactivado => 'Su empresa lo desactivó',
      ResultadoMarca.otroDia => 'El ticket era de otro día',
      ResultadoMarca.vencido => 'Ticket vencido',
      ResultadoMarca.valeYaUsado => 'Ese vale ya se había usado',
      ResultadoMarca.valeReservado => 'Ticket reservado para el almuerzo',
      ResultadoMarca.soloParaAlmuerzo => 'Sirve solo para el almuerzo',
      ResultadoMarca.qrVencido => 'QR vencido',
      ResultadoMarca.qrNoValido => 'QR no válido',
      ResultadoMarca.qrFijoNoAdmitido => 'Tenía que mostrar el QR que cambia',
      _ => 'El servidor no reconoce ese ticket',
    };

/// Lo que el mesón necesita ver después de marcar.
///
/// Un vale no es una inscripción: no tiene plato ni aparece en la lista del día, así que el
/// servidor manda aparte el nombre de quien lo presentó y la plata. Por eso esto no puede ser
/// solo un [Ticket].
class RespuestaMarca {
  const RespuestaMarca(this.resultado,
      {this.ticket, this.persona, this.opcion, this.monto, this.valor});

  final ResultadoMarca resultado;
  final Ticket? ticket;

  /// De quién es el ticket, cuando no hay inscripción de dónde sacar el nombre.
  final String? persona;

  /// El plato que eligió en su reserva, tal como lo manda el servidor desde el 14-12-2026 (`opcion`). Un
  /// servidor anterior no lo manda: entonces sale de la reserva ([ticket]), la de la respuesta o la de la
  /// copia del día.
  final String? opcion;

  /// Lo efectivamente cobrado.
  final num? monto;

  /// Lo que valía el ticket. Si la compra fue mayor, la diferencia se paga en efectivo.
  final num? valor;

  /// Nombre a mostrar, venga de donde venga.
  String? get nombre => persona?.isNotEmpty == true ? persona : ticket?.persona;

  /// Opción elegida a mostrar: la que mandó el servidor o, si falta, la de la reserva. Nulo = sin reserva.
  String? get opcionElegida {
    if (opcion?.trim().isNotEmpty == true) return opcion!.trim();
    final deLaReserva = ticket?.opcion.trim();
    return deLaReserva?.isNotEmpty == true ? deLaReserva : null;
  }

  /// La misma respuesta con la reserva de la copia del día, cuando el servidor no mandó la suya.
  RespuestaMarca conReserva(Ticket? reserva) => RespuestaMarca(resultado,
      ticket: ticket ?? reserva, persona: persona, opcion: opcion, monto: monto, valor: valor);

  /// Tolerante: un servidor anterior no manda `persona` ni `opcion`, y un tipo inesperado se ignora en
  /// vez de botar la lectura.
  factory RespuestaMarca.desdeJson(
          Map<String, dynamic> j, ResultadoMarca resultado, Ticket? ticket) =>
      RespuestaMarca(
        resultado,
        ticket: ticket,
        persona: _textoONulo(j['persona']),
        opcion: _textoONulo(j['opcion']),
        monto: j['monto'] is num ? j['monto'] as num : null,
        valor: j['valor'] is num ? j['valor'] as num : null,
      );
}

String? _textoONulo(Object? v) => v is String && v.trim().isNotEmpty ? v : null;

/// Resultado de marcar un ticket, ya interpretado para mostrarlo en pantalla.
enum ResultadoMarca {
  ok,
  yaConsumido,
  anulado,
  noExiste,
  otroDia,
  /// Su empresa lo desactivó. El ticket es válido, pero no se le sirve: casi siempre es
  /// alguien que ya no trabaja ahí.
  desactivado,
  /// Lo presentado era un vale acumulado y quedó cobrado.
  valeCobrado,
  /// El vale existe pero ya se había gastado.
  valeYaUsado,
  /// El ticket está comprometido con el almuerzo de hoy: se sirve en la fila, no se cobra.
  valeReservado,
  /// Se anotó pero su empresa todavía no le entrega el ticket.
  sinTicket,
  /// El ticket de esa empresa vale un almuerzo y nada más: en la caja no se cobra.
  soloParaAlmuerzo,
  /// El ticket venció sin alcanzar a usarse.
  vencido,
  /// Sin señal y el ticket no está en la copia del día: puede ser falso, de otro casino,
  /// o de alguien que se anotó después de la última descarga. No es un problema de red.
  fueraDeLaCopia,
  sinConexion,
  /// QR rotativo fuera de su ventana de 30 s: un pantallazo, o el celular con la hora muy corrida.
  qrVencido,
  /// QR rotativo con cifras que no calzan, o de un ticket o empresa que no corresponde.
  qrNoValido,
  /// Se leyó el QR fijo (o el código) de un ticket cuya empresa usa QR rotativo.
  qrFijoNoAdmitido,
}
