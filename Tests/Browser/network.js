// A stand-in for the private network, for the tests of other devices.
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const http = require("node:http");
const https = require("node:https");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");

const NAME = "home.private.test";

/// Ends the encryption and passes the browser's own address on, as Tailscale Serve does. In front of it,
/// a tap keeps every byte that crosses the network.
class Network {
  wire = [];

  async start(port) {
    this.folder = fs.mkdtempSync(path.join(os.tmpdir(), "localgpt-network-"));
    const file = (name) => path.join(this.folder, name);
    execFileSync("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=" + NAME,
                             "-addext", "subjectAltName=DNS:" + NAME, "-keyout", file("key"), "-out", file("cert")], { stdio: "ignore" });
    this.cert = fs.readFileSync(file("cert"));
    this.proxy = https.createServer({ key: fs.readFileSync(file("key")), cert: this.cert }, (request, response) => {
      const headers = { ...request.headers, "x-forwarded-for": "100.64.0.9", "tailscale-user-login": "sam@example.test" };
      // A connection of its own each time: the headers ask Home to close it, so it can't be used again.
      const onward = http.request({ agent: false, host: "127.0.0.1", port, method: request.method, path: request.url, headers }, (answer) => {
        response.writeHead(answer.statusCode, answer.headers);
        answer.pipe(response);
      });
      onward.on("error", () => response.destroy());
      response.on("close", () => onward.destroy());
      request.pipe(onward);
    });
    await new Promise((done) => this.proxy.listen(0, "127.0.0.1", done));
    this.tap = net.createServer((outer) => {
      const inner = net.connect(this.proxy.address().port, "127.0.0.1");
      for (const [from, to] of [[outer, inner], [inner, outer]]) {
        from.on("data", (data) => this.wire.push(data));
        from.on("error", () => to.destroy());
        from.pipe(to);
      }
    });
    await new Promise((done) => this.tap.listen(0, "127.0.0.1", done));
    this.port = this.tap.address().port;
    // Browsers have no list of names of their own. This one sends every connection to the tap.
    this.way = http.createServer().on("connect", (_, outer) => {
      const inner = net.connect(this.port, "127.0.0.1", () => { outer.write("HTTP/1.1 200 OK\r\n\r\n"); outer.pipe(inner).pipe(outer); });
      for (const [from, to] of [[outer, inner], [inner, outer]]) for (const event of ["error", "close"]) from.on(event, () => to.destroy());
    });
    await new Promise((done) => this.way.listen(0, "127.0.0.1", done));
    this.address = `https://${NAME}:${this.port}`;
  }

  /// For a browser on another device. The certificate was made for the test, so no browser knows it.
  get browser() { return { proxy: { server: "http://127.0.0.1:" + this.way.address().port }, ignoreHTTPSErrors: true }; }

  stop() {
    this.way?.close();
    this.tap?.close();
    this.proxy?.closeAllConnections();
    this.proxy?.close();
    if (this.folder) fs.rmSync(this.folder, { recursive: true, force: true });
  }
}

module.exports = { NAME, Network };
