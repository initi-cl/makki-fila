/// Comparar nombres como los compara una persona: sin mirar tildes ni mayúsculas. «nicolas», «NICOLAS» y «Nicolás» son el
/// mismo nombre (Nicolás, 27-11-2026: «si se escribe nicolas, igual buscar nicolás con tilde»).
library;

const _conTilde = 'áàäâãéèëêíìïîóòöôõúùüûñç';
const _sinTilde = 'aaaaaeeeeiiiiooooouuuunc';

/// El texto en minúsculas y sin tildes: la clave para ordenar y para buscar.
String sinTildes(String texto) {
  final buf = StringBuffer();
  for (final c in texto.toLowerCase().runes) {
    final ch = String.fromCharCode(c);
    final i = _conTilde.indexOf(ch);
    buf.write(i >= 0 ? _sinTilde[i] : ch);
  }
  return buf.toString();
}

/// Si <paramref>busqueda</paramref> aparece en <paramref>texto</paramref>, sin mirar tildes ni mayúsculas.
bool contieneSinTildes(String? texto, String busqueda) =>
    texto != null && sinTildes(texto).contains(sinTildes(busqueda.trim()));
