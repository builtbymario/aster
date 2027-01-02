# Aster Relay

El punto de encuentro entre Aster en el Mac y Aster en el iPhone cuando no están en la misma red. Pasa mensajes cifrados de uno a otro y nada más: no tiene la clave, no guarda nada y no deja mensajes en cola.

Solo hace falta si vas a usar el iPhone. El Mac no abre ningún puerto: los dos llaman al relay.

## Instalarlo

Necesitas una máquina con Docker, un dominio que apunte a ella (como `enlace.empresa.com`) y los puertos 80 y 443 abiertos.

1. Copia esta carpeta a la máquina, entra en ella y escribe tu dominio:

   ```sh
   echo "RELAY_DOMAIN=enlace.empresa.com" > .env
   docker compose up -d
   ```

2. Comprueba que responde: `curl https://enlace.empresa.com/health`.
3. En el Mac, abre Ajustes › iPhone, escribe `wss://enlace.empresa.com` y pulsa «Conectar un iPhone».

**Una sola copia.** Cada pareja de dispositivos se encuentra en la memoria del proceso. Con dos copias, el Mac y el iPhone podrían caer en copias distintas y no verse. Por lo mismo no sirve como función sin servidor.

**Con otro proxy**, pon `RELAY_BEHIND_PROXY=1` solo si ese proxy escribe `X-Forwarded-For` y el puerto 8787 no se alcanza desde fuera. Así los límites cuentan por dispositivo y no por proxy.

## Qué ve y qué no

Ve la dirección IP de cada dispositivo, cuándo se conecta y el tamaño de los mensajes. No ve su contenido: van cifrados con AES-GCM y una clave que solo está en el código QR, que no pasa por aquí. El relay recibe un testigo derivado de esa clave, del que no se puede sacar la clave.

Límites por dirección: 120 conexiones y 10 parejas nuevas por minuto. En total, 500 parejas. Un mensaje no puede pasar de 2 MB. Olvida una pareja tras una hora sin nadie conectado.

## Probarlo en tu Mac

Requiere Node.js 24.

```sh
npm install --no-package-lock
npm test
npm start
```

Escucha en `127.0.0.1:8787`. Las apps solo aceptan `ws://` en el propio equipo; para todo lo demás exigen `wss://`.

Las pruebas de este directorio comprueban que se encuentran las parejas, que se rechaza un testigo distinto, que nadie recibe lo de otra pareja, que no se repite nada al volver a conectar y los límites. El cifrado y las órdenes se prueban en `Tests/AsterMacTests`.
