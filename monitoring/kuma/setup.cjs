// Provision monitors via Uptime Kuma's authenticated Socket.IO interface.
const {io} = require('socket.io-client');
const socket = io(process.env.KUMA_URL || 'http://kuma:3001', {reconnection: true, timeout: 10000});
const monitors = new Map();
socket.on('monitorList', list => { for (const row of Object.values(list)) monitors.set(row.name, row); });
const call = (event, ...args) => new Promise((resolve, reject) => {
  socket.timeout(15000).emit(event, ...args, (error, response) => error ? reject(error) : resolve(response));
});
const desired = [
  {name: 'File Server · HTTPS readiness', type: 'http', url: 'https://file-server.skycanvasstudio.com/health/ready'},
  {name: 'File Server · database', type: 'port', hostname: 'postgres', port: 5432},
  {name: 'File Server · backups', type: 'http', url: 'http://backup:9101/health'},
  {name: 'File Server · disk space', type: 'http', url: 'http://backup:9101/disk'},
];
let started = false;
async function provision() {
  if (started) return; started = true;
  try {
    const needed = await call('needSetup');
    if (needed) {
      const setup = await call('setup', process.env.KUMA_USERNAME, process.env.KUMA_PASSWORD);
      if (!setup?.ok) throw new Error('Could not initialize administrator');
    }
    const login = await call('login', {username: process.env.KUMA_USERNAME, password: process.env.KUMA_PASSWORD});
    if (!login?.ok) throw new Error('Could not authenticate administrator');
    const listing = await call('getMonitorList');
    if (!listing?.ok) throw new Error('Could not list monitors');
    for (const monitor of desired) {
      if (monitors.has(monitor.name)) continue;
      const result = await call('add', {active: true, interval: 60, retryInterval: 30, maxretries: 2, timeout: 15, accepted_statuscodes: ['200-299'], notificationIDList: {}, conditions: [], kafkaProducerBrokers: [], kafkaProducerSaslOptions: {}, rabbitmqNodes: [], method: 'GET', maxredirects: 0, ...monitor});
      if (!result?.ok) throw new Error(`Could not add ${monitor.name}: ${result?.msg || 'unknown error'}`);
    }
    console.log('Uptime Kuma administrator and four monitoring checks configured');
    socket.disconnect();
    process.exit(0);
  } catch (error) {
    console.error(String(error.message)); socket.disconnect(); process.exit(1);
  }
}
socket.on('info', provision);
setTimeout(() => { console.error('Uptime Kuma setup timed out'); process.exit(1); }, 180000).unref();
