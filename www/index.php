<?php
// Minimaler Geigerzähler-Push-Empfänger für einen bestehenden Apache mit PHP.
// Keine Datenbank, keine Historie: nur der zuletzt gemeldete Wert wird gehalten.
//
// Ablage: /var/www/geiger/index.php (Docroot des bestehenden TLS-VirtualHost).
// Token und Zustand liegen außerhalb des Docroot.
//
// Endpunkte:
//   POST /api/geiger           Header: Authorization: Bearer <token>
//                              Body: {"cpm":123,"usv":0.987,"ts":optional}
//   GET  /api/geiger/latest    -> zuletzt gemeldete Werte als JSON
//
// Client-Beispiel (alle 30 s im bestehenden Bash-Skript):
//   curl -sS -m 5 -X POST https://www.server.at/index.php \
//     -H "Authorization: Bearer SECRETTOKEN" -H "Content-Type: application/json" \
//     -d "{\"cpm\":$cpm,\"usv\":$usv}"

declare(strict_types=1);

const STATE_FILE = '/var/lib/geiger/latest.json'; // beschreibbar für www-data
const TOKEN_FILE = '/var/lib/geiger/token';       // eine Zeile: der Token

function json_response(array $data, int $status = 200): void {
    http_response_code($status);
    header('Content-Type: application/json');
    header('Cache-Control: no-store');
    echo json_encode($data, JSON_UNESCAPED_SLASHES);
}

if (($_SERVER['REQUEST_METHOD'] ?? '') === 'POST') {
    $expected = @trim(file_get_contents(TOKEN_FILE));
    $given = $_SERVER['HTTP_AUTHORIZATION']
          ?? $_SERVER['REDIRECT_HTTP_AUTHORIZATION']
          ?? '';
    // "Bearer "-Präfix entfernen (nackter Token in der Datei)
    if (stripos($given, 'Bearer ') === 0) {
        $given = trim(substr($given, 7));
    }
    if ($expected === '' || !hash_equals($expected, $given)) {
        json_response(['error' => 'unauthorized'], 401);
        exit;
    }

    $in = json_decode(file_get_contents('php://input'), true);
    if (!is_array($in)
        || !isset($in['cpm'], $in['usv'])
        || !is_numeric($in['cpm']) || $in['usv'] < 0) {
        json_response(['error' => 'invalid payload'], 400);
        exit;
    }

    $state = [
        'cpm' => (float)$in['cpm'],
        'usv' => (float)$in['usv'],
        'ts'  => (int)($in['ts'] ?? time()),
    ];

    @mkdir(dirname(STATE_FILE), 0750, true);
    file_put_contents(
        STATE_FILE,
        json_encode($state),
        LOCK_EX
    );

    json_response(['status' => 'ok']);

} elseif (($_SERVER['REQUEST_METHOD'] ?? '') === 'GET') {
    $state = @file_get_contents(STATE_FILE);
    if ($state === false) {
        json_response(['error' => 'no data yet'], 404);
        exit;
    }
    header('Content-Type: application/json');
    header('Cache-Control: no-store');
    echo $state;

} else {
    json_response(['error' => 'method not allowed'], 405);
}
