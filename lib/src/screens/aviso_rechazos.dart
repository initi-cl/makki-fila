import 'package:flutter/material.dart';

import '../api/models.dart';
import '../app_state.dart';

/// Las marcas hechas sin señal que el servidor no aceptó al sincronizar, con nombre y motivo.
///
/// No es un aviso pasajero: la sincronización la hace sola el reintento de fondo, a veces sin
/// nadie mirando, y un SnackBar se perdería. Queda arriba de la pantalla principal y de la
/// lista hasta que alguien lo lea y toque «Entendido». Esas personas comieron y su almuerzo no
/// quedó registrado: alguien tiene que saberlo para revisarlo en el panel.
class AvisoRechazos extends StatelessWidget {
  const AvisoRechazos({super.key, required this.estado, this.margen = EdgeInsets.zero});

  final AppState estado;
  final EdgeInsets margen;

  static const _rojo = Color(0xFFC0392B);
  static const _maximo = 6;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: estado,
        builder: (context, _) {
          final rechazos = estado.rechazos;
          if (rechazos.isEmpty) return const SizedBox.shrink();
          final visibles = rechazos.take(_maximo).toList();
          return Container(
            key: const ValueKey('aviso.rechazos'),
            margin: margen,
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
                      rechazos.length == 1
                          ? 'El servidor no aceptó 1 marca hecha sin señal. No quedó registrada como servida:'
                          : 'El servidor no aceptó ${rechazos.length} marcas hechas sin señal. '
                              'No quedaron registradas como servidas:',
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                  ),
                ]),
                const SizedBox(height: 6),
                for (final r in visibles)
                  Padding(
                    padding: const EdgeInsets.only(left: 28, bottom: 3),
                    child: Text(_linea(r), style: const TextStyle(fontSize: 13)),
                  ),
                if (rechazos.length > _maximo)
                  Padding(
                    padding: const EdgeInsets.only(left: 28, bottom: 3),
                    child: Text('y ${rechazos.length - _maximo} más',
                        style: const TextStyle(fontSize: 13, color: Colors.black54)),
                  ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    key: const ValueKey('aviso.rechazos.cerrar'),
                    onPressed: estado.descartarRechazos,
                    child: const Text('Entendido'),
                  ),
                ),
              ],
            ),
          );
        },
      );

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
