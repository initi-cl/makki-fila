import 'package:flutter/material.dart';

import '../api/models.dart';
import '../app_state.dart';

/// Las marcas hechas sin señal que el servidor no aceptó al sincronizar, con nombre y motivo.
///
/// No es un aviso pasajero: la sincronización la hace sola el reintento de fondo, a veces sin
/// nadie mirando, y un SnackBar se perdería. Queda arriba de la pantalla principal y de la
/// lista hasta que alguien lo lea y toque «Entendido». Esas personas comieron y su almuerzo no
/// quedó registrado: alguien tiene que saberlo para revisarlo en el panel.
///
/// Muestra los primeros [_maximo] y, si hay más, «Ver todos» los despliega (con su propio
/// desplazamiento, para no tapar la lista): «Entendido» los cierra todos, así que quien atiende
/// tiene que poder leerlos todos antes.
class AvisoRechazos extends StatefulWidget {
  const AvisoRechazos({super.key, required this.estado, this.margen = EdgeInsets.zero});

  final AppState estado;
  final EdgeInsets margen;

  @override
  State<AvisoRechazos> createState() => _AvisoRechazosState();
}

class _AvisoRechazosState extends State<AvisoRechazos> {
  static const _rojo = Color(0xFFC0392B);
  static const _maximo = 6;

  /// Alto tope de la lista desplegada: con decenas de rechazos, el aviso no se come la pantalla.
  static const _altoDesplegado = 260.0;

  bool _todos = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.estado,
        builder: (context, _) {
          final rechazos = widget.estado.rechazos;
          if (rechazos.isEmpty) return const SizedBox.shrink();
          final hayMas = rechazos.length > _maximo;
          final desplegado = _todos && hayMas;
          final lineas = [
            for (final r in desplegado ? rechazos : rechazos.take(_maximo))
              Padding(
                padding: const EdgeInsets.only(left: 28, bottom: 3),
                child: Text(_linea(r), style: const TextStyle(fontSize: 13)),
              ),
          ];
          return Container(
            key: const ValueKey('aviso.rechazos'),
            margin: widget.margen,
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 4),
            decoration: BoxDecoration(
              color: const Color(0xFFFDECEA),
              border: Border.all(color: _rojo.withValues(alpha: .55)),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(children: [
                  const Icon(Icons.error_outline, color: _rojo, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _titulo(rechazos),
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                  ),
                ]),
                const SizedBox(height: 6),
                if (desplegado)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: _altoDesplegado),
                    child: SingleChildScrollView(
                      key: const ValueKey('aviso.rechazos.lista'),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: lineas,
                      ),
                    ),
                  )
                else
                  ...lineas,
                if (hayMas && !desplegado)
                  Padding(
                    padding: const EdgeInsets.only(left: 28, bottom: 3),
                    child: Text('y ${rechazos.length - _maximo} más',
                        style: const TextStyle(fontSize: 13, color: Colors.black54)),
                  ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (hayMas)
                      TextButton(
                        key: const ValueKey('aviso.rechazos.ver-todos'),
                        onPressed: () => setState(() => _todos = !_todos),
                        child: Text(desplegado ? 'Ver menos' : 'Ver todos (${rechazos.length})'),
                      ),
                    TextButton(
                      key: const ValueKey('aviso.rechazos.cerrar'),
                      onPressed: () {
                        setState(() => _todos = false);
                        widget.estado.descartarRechazos();
                      },
                      child: const Text('Entendido'),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      );

  /// Si alguna está «por confirmar» (el ticket ya figuraba cobrado y pudo ser esta misma marca),
  /// no se afirma que ninguna quedó sin registrar: se pide revisarlas.
  static String _titulo(List<MarcaRechazada> rechazos) {
    final n = rechazos.length;
    if (rechazos.any((r) => r.porConfirmar)) {
      return n == 1
          ? 'Hay 1 marca hecha sin señal para revisar en el panel:'
          : 'Hay $n marcas hechas sin señal para revisar en el panel:';
    }
    return n == 1
        ? 'El servidor no aceptó 1 marca hecha sin señal. No quedó registrada como servida:'
        : 'El servidor no aceptó $n marcas hechas sin señal. No quedaron registradas como servidas:';
  }

  static String _linea(MarcaRechazada r) {
    final partes = [
      r.persona,
      if (r.opcion != null && r.opcion!.isNotEmpty) r.opcion!,
    ].join(' · ');
    final hora = r.cuandoUtc == null ? '' : ' (marcado a las ${_hora(r.cuandoUtc!)})';
    return '• $partes — ${r.motivo}$hora';
  }

  static String _hora(DateTime utc) {
    final l = utc.toLocal();
    return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
  }
}
