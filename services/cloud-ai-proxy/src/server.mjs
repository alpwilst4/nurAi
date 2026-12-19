import { createProxyServer } from './proxy.mjs';

const port = Number(process.env.PORT ?? 8080);
const server = createProxyServer();

server.listen(port, '0.0.0.0', () => {
  console.log(`nurai-ai-proxy listening on :${port}`);
});
