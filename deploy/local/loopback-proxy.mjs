// Local-test helper (NOT used in OKD). The agent image binds its web surfaces
// (zellij 8082, opencode service 15000, dewey 3333) to 127.0.0.1 inside the
// container by design. For the plain-Podman local test this forwards
// 0.0.0.0:<listen> -> 127.0.0.1:<target> so `podman run -p 127.0.0.1:H:<listen>`
// can reach them from the host. Production exposure stays behind the gateway.
import net from 'node:net';

const pairs = process.argv.slice(2)
  .map((a) => a.split(':').map(Number))
  .filter(([listen, target]) => Number.isInteger(listen) && Number.isInteger(target));

if (pairs.length === 0) {
  console.error('usage: node loopback-proxy.mjs <listen>:<target> [...]');
  process.exit(1);
}

for (const [listen, target] of pairs) {
  const server = net.createServer((from) => {
    const to = net.connect({ host: '127.0.0.1', port: target }, () => {
      from.pipe(to);
      to.pipe(from);
    });
    const close = () => {
      from.destroy();
      to.destroy();
    };
    from.on('error', close);
    to.on('error', close);
    from.on('close', close);
    to.on('close', close);
  });
  server.listen(listen, '0.0.0.0', () => {
    console.log(`forward :${listen} -> 127.0.0.1:${target}`);
  });
}
