// GADU Turnos - genera favicons, iconos PWA y OG desde el emblema maestro.
// La generacion real usa Pillow (Python); este wrapper mantiene el comando
// historico `node generate-icons.js`.
'use strict';
const { spawnSync } = require('child_process');
const path = require('path');

const python = process.env.PYTHON || (process.platform === 'win32' ? 'python' : 'python3');
const resultado = spawnSync(python, [path.join(__dirname, 'generate-icons.py')], { stdio: 'inherit' });
if (resultado.error) {
    console.error('No se pudo iniciar ' + python + ': ' + resultado.error.message);
    process.exit(1);
}
process.exit(resultado.status === null ? 1 : resultado.status);
