// Stands in for schemastore.org. The first argument selects the fault.
import http from "node:http";

const mode = process.argv[2];
const base = "http://127.0.0.1:8977";
const list = JSON.stringify({
  $schema: "https://www.schemastore.org/schema-catalog.json",
  version: 1,
  schemas: [
    { name: "good", fileMatch: ["good.yml"], url: `${base}/number.json` },
    { name: "bad", fileMatch: ["bad.yml"], url: `${base}/number.json` },
    { name: "lost", fileMatch: ["lost.yml"], url: `${base}/lost.json` },
  ],
});
const answers = {
  "/schema-catalog.json": JSON.stringify({ type: "object", required: ["schemas", "version", "$schema"] }),
  "/number.json": JSON.stringify({ properties: { value: { type: "number" } } }),
};
let listRequests = 0;

http
  .createServer((request, response) => {
    if (request.url !== "/api/json/catalog.json") {
      response.statusCode = request.url in answers ? 200 : 503;
      return response.end(answers[request.url]);
    }
    listRequests++;
    const half = list.slice(0, list.length / 2);
    // v8r asks up to six times by itself, so six faults need a second start.
    if (mode === "unavailable" || (mode === "recovers" && listRequests <= 6)) {
      response.statusCode = 503;
      return response.end();
    }
    if (mode === "short") return response.end(half);
    if (mode === "web-page") return response.end("<html>busy</html>");
    if (mode === "empty") return response.end('{"schemas":[]}');
    if (mode === "cut") {
      response.writeHead(200, { "content-length": list.length });
      response.write(half);
      return setTimeout(() => response.destroy(), 100);
    }
    return response.end(list);
  })
  .listen(8977, "127.0.0.1");
