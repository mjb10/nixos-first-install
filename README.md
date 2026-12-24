# nixos-first-install
Scripts para primera instalación de NixOS para servers VPS probados en Upcloud y para computadoras personales.

---
<div align="center">
    <h3> Comandos para servidores VPS </h3>
</div>

Al recién crear el VPS Nixos va a bootear el CD/DVD de instalacion. Entonces optar por uno de estos comandos que estan a continuación.

#### (Opción 1) Para discos MBR/MSDOS (BIOS):

*(¡Este es el correcto para VPS Upcloud!)*
```bash
curl -sSL https://raw.githubusercontent.com/mjb10/nixos-first-install/refs/heads/main/install-msdos-vps.sh | bash
```
---

#### (Opción 2) Para discos GPT (UEFI): 

```bash
curl -sSL https://raw.githubusercontent.com/mjb10/nixos-first-install/refs/heads/main/install-gpt-vps.sh | bash
```
---
#### Próximos pasos:

**1.** Durante la ejecución del script se consultará el nombre para el nuevo usuario, su clave y el nombre del perfil de Nix (si vas a usar `connect-repo`, tiene que coincidir con el nombre de la configuración en el `flake.nix` del repo, `nixosConfigurations.<nombre>`; si lo dejás vacío se usa `nixos`) y el dominio de Headscale (por ejemplo `headscale.midominio.com`). **Antes de encender el server**, ese dominio tiene que tener un registro DNS A apuntando a la IP pública del server, con los puertos 80 y 443 abiertos: se usan para sacar el certificado HTTPS (Let's Encrypt). Si no tenés dominio, dejalo vacío: el script muestra la IP que detectó y te deja confirmarla o escribir otra, y Headscale queda en `http://[IP]:8080`, sin HTTPS (no recomendado: los dispositivos no pueden verificar que hablan con tu server, y alguna app de Tailscale podría no aceptarlo). Luego de apagado el server y quitado CD/DVD de instalación: encender el server.

**2.** Luego loguearse con el nuevo usuario via ssh:
```bash
ssh -o UserKnownHostsFile=/tmp/known_hosts_tmp -o StrictHostKeyChecking=no [nombre de usuario creado]@[IP del servidor]
```

**3.** Una vez ingresado al server con usuario 'nixi' ejecutar este comando:
```bash
connect-repo
```
**4.** Seguir los pasos. Después de la URL del repo se pide el nombre de la rama: si lo dejás vacío, se usa la rama principal del repo. El VPS se va a actualizar con el nuevo repo y se reiniciará. Si la actualización falla (por ejemplo, porque la rama no existe), no se reinicia: revisá el error y volvé a intentar con `update && sudo reboot`.

**5. Tailnet (Headscale + Tailscale).** El server corre Headscale (el servidor de coordinación de Tailscale) en `https://[dominio de Headscale]` (o en `http://[IP]:8080` si no pusiste dominio; en ese caso, usá esa URL en lugar de la del dominio en todo lo que sigue) y, desde el primer arranque, se une solo a su propia tailnet como un nodo más. Para comprobarlo: `tailscale status`. Para sumar otro dispositivo, ejecutá en el server:
```bash
tailnet-key
```
Muestra una clave de un solo uso (vence en 1 hora) y el comando para ejecutar en el dispositivo nuevo (`sudo tailscale up --login-server https://[dominio de Headscale] --auth-key …`). En las apps de Tailscale (Android, iOS, macOS, Windows), configurá `https://[dominio de Headscale]` como servidor personalizado e iniciá sesión: la página que se abre muestra un comando `headscale auth register …` que se ejecuta en el server con `sudo`.

⚠️ La tailnet solo sigue funcionando después de `connect-repo` si el `flake.nix` del repo también configura Headscale (con la misma URL), Caddy (si usás dominio) y Tailscale.

<br>

<div align="center">
    <h3> Comandos para PCs </h3>
</div>

#### (Opción 1) Para discos MBR/MSDOS (BIOS):
```bash
curl -sSL https://raw.githubusercontent.com/mjb10/nixos-first-install/refs/heads/main/install-msdos-pc.sh | bash
```
---
#### (Opción 2) Para discos GPT (UEFI): 
```bash
curl -sSL https://raw.githubusercontent.com/mjb10/nixos-first-install/refs/heads/main/install-gpt-pc.sh | bash
```
---
#### Sumar la PC a la tailnet del VPS:

⚠️ Por ahora `connect-tailnet` solo viene en la opción 1 (MBR/MSDOS): en `install-gpt-pc.sh` está desactivado.

Las PCs no corren Headscale: se suman como clientes a la tailnet del VPS (paso 5 de VPS). Primero ejecutá `tailnet-key` en el VPS. Después, en la PC:
```bash
connect-tailnet
```
Te pide la URL de Headscale y la clave que mostró `tailnet-key` (la clave no se ve mientras la escribís). Si falla, generá otra clave con `tailnet-key`: cada una sirve una sola vez y vence en 1 hora.

<br>

<div align="center">
    <h3> EXO Wings K1322 (instala directamente desde tu repo) </h3>
</div>

```bash
curl -sSL https://raw.githubusercontent.com/mjb10/nixos-first-install/refs/heads/main/install-gpt-lowspec-exo.sh | bash
```

⚠️ Borra el disco que confirmes (en la EXO, la eMMC con Windows). Correlo solo desde el USB de instalación de NixOS, con red y con Secure Boot apagado. También se puede usar en PCs con UEFI.

Este script no instala un sistema mínimo: instala directamente la configuración de tu repo (`nixos-install --flake`), así que después no hace falta `connect-repo`. Necesitás un repo con un `flake.nix` que defina todo el sistema: los usuarios (con sus contraseñas), SSH, Limine con `BOOTIA32.EFI` para la EXO y el comando `update`.

**1.** Antes de tocar cualquier disco, el script:
- pide la contraseña de root dos veces. Es la única que pone: los usuarios salen del flake;
- pide el nombre del perfil de Nix, que tiene que coincidir con `nixosConfigurations.<nombre>` del flake (si lo dejás vacío, usa `nixos`);
- muestra una deploy key: agregala en GitHub, en el repo del flake (*Settings → Deploy keys*; con permiso de lectura alcanza);
- pide la URL SSH del repo (`git@github.com:usuario/repo.git`) y la rama (si la dejás vacía, usa la principal). Si no puede leer el repo con esa clave, vuelve a preguntar.

**2.** Elige solo el disco (en la EXO, la eMMC), te muestra sus particiones y pide `YES`. Si hay otro disco, como la microSD de la ranura, te ofrece borrarlo también y dejarlo vacío en ext4 (etiqueta `microSD`) para guardar archivos; con Enter queda como está. No se monta solo: montala cuando la necesites con `mkdir -p ~/microSD && sudo mount LABEL=microSD ~/microSD`.

**3.** Instala el sistema de tu repo. Si falla (por ejemplo, por un perfil mal escrito o un corte de red), podés reintentar sin volver a particionar. Al final copia la deploy key al sistema nuevo, para que `update` pueda seguir actualizando desde el repo, borra lo que la instalación dejó sin usar y apaga la máquina.

**Si el script se corta con un error,** volvé a correr el mismo `curl`. Las preguntas del paso 1 se repiten. En la misma sesión del USB, la deploy key es la misma y no hace falta cargarla de nuevo; si reiniciaste el USB (por ejemplo, después de un cuelgue), la clave es nueva: cargala en GitHub y borrá la anterior. Si el disco ya tiene las particiones de la corrida anterior, el script lo avisa y te deja elegir:
- `YES`: sigue desde donde quedó. No borra nada, formatea solo lo que faltaba y vuelve a correr la instalación, que aprovecha lo que ya se había descargado o compilado.
- `ERASE`: borra el disco y empieza de cero.

**4.** Sacá el USB y encendé: arranca directamente con la configuración de tu repo.

<br>

<div align="center">
    <h3> Cualquier máquina, con UEFI o BIOS (instala directamente desde tu repo, sin swap) </h3>
</div>

```bash
curl -sSL https://raw.githubusercontent.com/mjb10/nixos-first-install/refs/heads/main/install-lowspec-noswap-limine.sh | bash
```

⚠️ Borra el disco que confirmes. Correlo solo desde el USB de instalación de NixOS, con red, y si la máquina arranca por UEFI, con Secure Boot apagado.

Los pasos son los mismos que en la sección anterior (1 a 4). Las diferencias:
- **Sirve para cualquier máquina**, arranque el USB por UEFI o por BIOS. El disco queda siempre en GPT, con una partición EFI (para UEFI de 64 y de 32 bits) y una partición BIOS boot (para BIOS). Antes de formatear, el script comprueba que la tabla haya quedado así.
- **No crea partición swap:** root ocupa todo el disco. Si querés swap en el sistema instalado, declarala en el flake (`swapDevices` o `zramSwap`).
- **Modo de bajo consumo, solo si hace falta:** se activa si la máquina tiene batería, si tiene menos de 5 GiB de RAM o las dos cosas. En ese modo usa un solo núcleo, baja la pantalla al 5 % y hace una descarga y una compilación por vez. La instalación tarda más, pero la batería aguanta. En las demás máquinas instala con todos los núcleos. Al empezar la instalación, el script dice si lo activó y por qué.
- **Tu flake tiene que instalar el cargador de arranque para los dos firmwares.** El script le pasa el disco en la variable `DISK`, sin `/dev/` (p. ej. `sda`), que el flake lee con `builtins.getEnv "DISK"`.
  - Con Limine: `biosSupport = true`, `biosDevice = "/dev/${DISK}"`, `partitionIndex = 3`, `efiSupport = true` y `efiInstallAsRemovable = true`, más `BOOTIA32.EFI` si la máquina tiene UEFI de 32 bits.
  - Con GRUB: `device = "/dev/${DISK}"`, `efiSupport = true` y `efiInstallAsRemovable = true`.
- **Limine 12.11.2 durante la instalación:** si tu flake usa Limine, el script lo instala en la versión 12.11.2, aunque el nixpkgs de tu flake traiga otra.
  - Vale solo para la instalación. Si querés quedarte con esa versión, fijala también en tu flake: si tu `update` regenera el hardware (`nixos-generate-config`) o pasa su propio `-I hardware=`, el primer `update` vuelve a la versión de tu flake.
  - Esa versión no está en el caché de NixOS, así que Limine se compila en la máquina, y la instalación tarda unos minutos más.
  - Tu flake tiene que construir Limine desde `pkgs.limine` (también vale `pkgs.limine.override { … }`) y aceptar overlays de nixpkgs: con `readOnlyPkgs`, la instalación falla.
- **Al final te dice qué quedó instalado** para UEFI de 64 bits, UEFI de 32 bits y BIOS, y qué versión de Limine quedó en el disco. Si falta BIOS o UEFI de 64 bits, te dice qué le falta al flake. Si Limine no quedó en la 12.11.2, te avisa. En esos casos espera Enter antes de apagar.
- **BIOS muy viejas:** algunas solo arrancan un disco que tenga una partición marcada como activa en el MBR, y un disco GPT no la tiene. El script no la marca, porque con esa marca algunos UEFI dejan de arrancar el disco. Si te toca una de esas máquinas, marcala a mano desde el USB de instalación, sabiendo que ese disco puede dejar de arrancar por UEFI: `sudo parted /dev/<disco> disk_set pmbr_boot on`.

<br>

<div align="center">
    <h3> Cualquier máquina, con UEFI o BIOS, para un flake con GRUB (instala directamente desde tu repo, sin swap) </h3>
</div>

```bash
curl -sSL https://raw.githubusercontent.com/mjb10/nixos-first-install/refs/heads/main/install-lowspec-noswap-grub.sh | bash
```

⚠️ Borra el disco que confirmes. Correlo solo desde el USB de instalación de NixOS, con red, y si la máquina arranca por UEFI, con Secure Boot apagado.

Es la misma instalación que la sección anterior, para un flake que usa GRUB en vez de Limine. Las diferencias:
- **Tu flake tiene que instalar GRUB para los dos firmwares:** `boot.loader.grub.device = "/dev/${DISK}"` (BIOS), `efiSupport = true` y `efiInstallAsRemovable = true` (UEFI de 64 bits), con `boot.loader.efi.canTouchEfiVariables = false`.
- **UEFI de 32 bits:** GRUB se instala para UEFI de 64 bits o para UEFI de 32 bits, no para los dos. Para una máquina con UEFI de 32 bits, agregá `boot.loader.grub.forcei686 = true`, y el disco deja de arrancar con UEFI de 64 bits. Para un disco que arranque con los dos, usá la sección anterior, con Limine.
- **No fija ninguna versión de Limine:** al final te dice qué quedó instalado para UEFI de 64 bits, UEFI de 32 bits y BIOS, y qué le falta al flake si falta algo, pero no muestra ninguna versión.