# Distrito Pádel · Reservas

Web de reservas para las 3 canchas de Distrito Pádel (Sunchales).
Turnos de 1 h 30; la cancha se asigna **al azar entre las que estén libres** en ese horario.

Stack: HTML + JS (un solo `index.html`) · Supabase (base, funciones, login del panel) · Vercel (hosting).

## Qué hace

**Público** (`/`)
- Elegís día (hoy + 14 días, configurable) → horario → nombre y celular → confirmar.
- La base elige una cancha libre al azar y devuelve la cancha y un código de 6 caracteres.
- Cada horario muestra cuántas canchas quedan (y "Completo" o "Ya pasó").
- **Mi reserva**: buscás con celular + nombre y podés cancelar (hasta X horas antes, configurable).

**Panel** (`/#admin`)
- Se entra desde `/admin` (no hay link visible para los clientes). Login con usuario de Supabase (solo los que estén en la tabla `admins`).
- Agenda por día: grilla horarios × canchas, con ocupación.
- Tocar un turno libre: cargar una reserva a mano (los que llaman) o **bloquear** la cancha (clases, torneos, mantenimiento).
- Tocar uno ocupado: ver datos, escribirle por WhatsApp, cancelar/desbloquear.
- Configuración: nombre, WhatsApp del club, horarios de inicio, duración, días para adelante, horas para cancelar y canchas habilitadas.

## Seguridad / lógica clave (`supabase/schema.sql`)
- Restricción `sin_superposicion` (exclusion constraint con `btree_gist`): **la base misma** impide que una cancha tenga dos turnos superpuestos, aunque dos personas reserven en el mismo segundo. Si pasa, `reservar()` prueba con otra cancha libre.
- El público no puede leer la tabla `reservas` (RLS): solo usa las funciones `disponibilidad`, `reservar`, `mis_reservas` y `cancelar_reserva`.
- Horarios en hora argentina (`America/Argentina/Buenos_Aires`).

## Puesta en marcha
1. **Supabase**: crear proyecto → SQL Editor → pegar y correr `supabase/schema.sql`.
2. **Usuario del panel**: Authentication → Users → Add user (email + contraseña). Después, en SQL Editor:
   ```sql
   insert into admins (user_id) select id from auth.users where email = 'MAIL_DEL_ADMIN';
   ```
3. Authentication → Sign In / Providers → desactivar "Allow new users to sign up".
4. En `index.html`, completar `SUPABASE_URL` y `SUPABASE_ANON_KEY` (Settings → API). Si quedan vacíos, la página anda en **modo demo**.
5. **Vercel**: subir la carpeta a un repo de GitHub → Vercel → Add New Project → importar el repo → Deploy (no necesita build).

## Pendientes posibles
- Seña con Mercado Pago.
- Precio por turno y caja del día.
- Turnos fijos semanales (el mismo grupo todos los martes).
- Recordatorio por WhatsApp.
