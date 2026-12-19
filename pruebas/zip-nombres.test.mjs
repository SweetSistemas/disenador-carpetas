// Prueba de regresión: nombres de carpetas hermanas repetidos al descargar el .zip
// Ejecutar con: node --test pruebas/zip-nombres.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

// Saca del index.html las funciones de la descarga para probarlas sin navegador
const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");
const fuente = (nombre) => {
  const i = html.indexOf("function " + nombre + "(");
  assert.ok(i >= 0, "No encuentro " + nombre + " en index.html");
  const fin = html.indexOf("\n}\n", i);
  return html.slice(i, fin + 2);
};
const { rutasCarpetas, zipDeCarpetas } = new Function(
  ["nombreSeguro", "rutasCarpetas", "zipDeCarpetas"].map(fuente).join("\n") + "\nreturn { rutasCarpetas, zipDeCarpetas };"
)();

// Nombres de las entradas del directorio central del ZIP
async function entradasZip(blob) {
  const b = new DataView(await blob.arrayBuffer()), dec = new TextDecoder();
  const fin = b.byteLength - 22;
  assert.equal(b.getUint32(fin, true), 0x06054b50);
  const total = b.getUint16(fin + 10, true);
  let p = b.getUint32(fin + 16, true);
  const nombres = [];
  for (let k = 0; k < total; k++) {
    assert.equal(b.getUint32(p, true), 0x02014b50);
    const n = b.getUint16(p + 28, true), extra = b.getUint16(p + 30, true), coment = b.getUint16(p + 32, true);
    nombres.push(dec.decode(new Uint8Array(b.buffer, p + 46, n)));
    p += 46 + n + extra + coment;
  }
  return nombres;
}

const carpeta = (nombre, hijos = []) => ({ nombre, hijos });

test("hermanas «Reservas», «reservas» y «reservas (2)» quedan en rutas distintas", async () => {
  const arbol = [
    carpeta("Reservas"),
    carpeta("reservas", [carpeta("2027")]),
    carpeta("reservas (2)", [carpeta("Enero")]),
  ];
  const rutas = rutasCarpetas(arbol);
  const entradas = await entradasZip(zipDeCarpetas(rutas.map((r) => r.ruta)));

  const padres = entradas.filter((e) => !e.slice(0, -1).includes("/"));
  assert.equal(padres.length, 3);
  assert.equal(new Set(padres.map((e) => e.toLowerCase())).size, 3, "Dos ramas comparten carpeta: " + padres.join(", "));
  assert.ok(entradas.includes("reservas (3)/2027/"), "Falta reservas (3)/2027 en " + entradas.join(", "));
  assert.ok(entradas.includes("reservas (2)/Enero/"), "Falta reservas (2)/Enero en " + entradas.join(", "));

  // Los nombres que se ven en la app y en el CSV no cambian
  assert.deepEqual(rutas.map((r) => r.nombres.join(" / ")), ["Reservas", "reservas", "reservas / 2027", "reservas (2)", "reservas (2) / Enero"]);
});
