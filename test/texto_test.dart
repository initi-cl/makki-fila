import 'package:flutter_test/flutter_test.dart';
import 'package:makki_fila/src/texto.dart';

void main() {
  test('la búsqueda ignora tildes y mayúsculas en los dos sentidos', () {
    for (final q in ['nicolas', 'NICOLAS', 'Nicolás', 'nicolás', ' Nico ']) {
      expect(contieneSinTildes('Nicolás Prieto', q), isTrue, reason: q);
    }
    expect(contieneSinTildes('NICOLAS PRIETO', 'nicolás'), isTrue);
    expect(contieneSinTildes('María José Núñez', 'nunez'), isTrue);
    expect(contieneSinTildes('ÁVILA, Rosa', 'avila'), isTrue);
  });

  test('no encuentra lo que no está, ni con un texto nulo', () {
    expect(contieneSinTildes('Nicolás Prieto', 'nicola s'), isFalse);
    expect(contieneSinTildes(null, 'nicolas'), isFalse);
  });

  test('sinTildes deja minúsculas sin acentos', () {
    expect(sinTildes('Ñuñoa ÁÉÍÓÚ Ü'), 'nunoa aeiou u');
  });
}
