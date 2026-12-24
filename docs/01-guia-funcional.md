# 1. Documentación Funcional: Centro Multimedia Automatizado

Este documento describe, desde un punto de vista funcional, qué hace cada uno de los componentes instalados en el centro multimedia y cómo colaboran entre sí para automatizar el ciclo de vida completo de películas y series, desde la petición del usuario hasta su reproducción en la Google TV.

---

## 1. Visión general del sistema

El sistema funciona como un **servicio de streaming privado y automatizado** dentro de la red doméstica. En lugar de buscar archivos manualmente, descargarlos, renombrarlos, buscar subtítulos y copiarlos a carpetas para la televisión, el usuario solo interactúa habitualmente con **dos aplicaciones**:

1. **Seerr** — para explorar el catálogo y pedir películas o series con un clic.
2. **Jellyfin** — para reproducirlas en la Google TV (o en cualquier móvil/navegador).

Todo lo que ocurre entre medias (búsqueda, descarga, organización sin duplicar espacio, descarga de subtítulos y actualización de la biblioteca) sucede de forma automática en segundo plano.

---

## 2. Mapa de relaciones y flujo completo

```mermaid
flowchart LR
    U["Usuario (Móvil / PC)"] -->|"1. Busca y solicita"| SEERR["Seerr (Catálogo y peticiones)"]
    SEERR -->|"Consulta catálogo y login"| JF["Jellyfin (Servidor multimedia)"]
    SEERR -->|"2a. Envía película"| RAD["Radarr (Gestor de películas)"]
    SEERR -->|"2b. Envía serie"| SON["Sonarr (Gestor de series)"]

    PROW["Prowlarr (Indexadores)"] -->|"Sincroniza indexadores"| RAD
    PROW -->|"Sincroniza indexadores"| SON

    RAD -->|"3. Busca y envía descarga"| QBIT["qBittorrent (Descargas)"]
    SON -->|"3. Busca y envía descarga"| QBIT

    QBIT -->|"4. Guarda en downloads/"| DISK["Almacenamiento compartido (/home/jesus/media)"]
    RAD -->|"5. Renombra y crea hardlink en library/movies"| DISK
    SON -->|"5. Renombra y crea hardlink en library/tv"| DISK

    RAD -->|"6a. Notifica nueva película"| JF
    SON -->|"6a. Notifica nuevo episodio"| JF
    RAD -->|"Informa catálogo"| BAZ["Bazarr (Subtítulos)"]
    SON -->|"Informa catálogo"| BAZ
    BAZ -->|"6b. Descarga .srt en español en library/"| DISK

    DISK -->|"Lectura (solo lectura)"| JF
    JF -->|"7. Reproducción Direct Play"| TV["Google TV (Salón)"]
```

### Ciclo de vida paso a paso de una petición

```mermaid
sequenceDiagram
    actor Usuario
    participant Seerr
    participant RadarrSonarr as Radarr / Sonarr
    participant Prowlarr
    participant qBittorrent
    participant Bazarr
    participant Jellyfin
    actor GoogleTV as Google TV

    Usuario->>Seerr: Busca película/serie y pulsa "Solicitar"
    Seerr->>RadarrSonarr: Registra el título y dispara búsqueda automática
    RadarrSonarr->>Prowlarr: Consulta indexadores configurados
    Prowlarr-->>RadarrSonarr: Devuelve candidatos (calidad / idioma)
    RadarrSonarr->>qBittorrent: Envía torrent con categoría "movies" o "tv"
    qBittorrent->>qBittorrent: Descarga en /data/downloads/{movies,tv}
    RadarrSonarr->>RadarrSonarr: Detecta fin de descarga, renombra y crea hardlink en /data/library
    RadarrSonarr->>Jellyfin: Notifica nuevo contenido vía API
    Bazarr->>RadarrSonarr: Detecta nuevo título sin subtítulos en español
    Bazarr->>Bazarr: Descarga subtítulo .srt junto al archivo de vídeo
    Jellyfin->>GoogleTV: Muestra carátula, metadatos y subtítulos listos para ver
```

---

## 3. Descripción funcional de cada componente

### 3.1. Jellyfin — Servidor multimedia y reproductor
- **Rol:** Es el "Netflix privado" del sistema. Lee las bibliotecas de películas y series, descarga metadatos (carátulas, sinopsis, reparto, puntuaciones), gestiona perfiles de usuario, recuerda por dónde ibas viendo cada título y transmite el vídeo a los clientes.
- **Cliente objetivo:** Aplicación oficial de **Jellyfin para Google TV** en la red local, priorizando *Direct Play* (reproducción directa sin recodificación por GPU).
- **Relación con el resto:**
  - Es la fuente de autenticación y estado del catálogo para **Seerr**.
  - Recibe notificaciones instantáneas de **Radarr** y **Sonarr** cuando se importa un título nuevo para refrescar la biblioteca al momento.
  - Solo tiene permiso de **lectura** sobre `/media` (las bibliotecas ya organizadas), por lo que nunca modifica ni borra archivos originales.

### 3.2. Seerr — Portal web de descubrimiento y peticiones
- **Rol:** Es la puerta de entrada para pedir contenido. Ofrece una interfaz moderna estilo catálogo (tendencias, estrenos, populares, buscador por título/actor) donde cualquier usuario autorizado puede solicitar una película o serie (incluso temporadas concretas) con un botón.
- **Por qué Seerr:** Es el sucesor oficial unificado que fusionó **Jellyseerr** y **Overseerr** en un único proyecto mantenido activamente.
- **Relación con el resto:**
  - Inicia sesión contra **Jellyfin** y sincroniza qué películas/series ya existen para marcarlas como *Disponibles* y evitar peticiones duplicadas.
  - Envía automáticamente las peticiones de películas a **Radarr** y las de series a **Sonarr**.

### 3.3. Prowlarr — Gestor centralizado de indexadores
- **Rol:** Centraliza en un único panel todos los **indexadores** (buscadores de torrents) en lugar de tener que configurarlos y mantenerlos duplicados en Radarr y Sonarr por separado.
- **Relación con el resto:**
  - Está enlazado en modo *Full Sync* con **Radarr** y **Sonarr**: cada vez que añades, modificas o pruebas un indexador en Prowlarr, se propaga automáticamente a ambas aplicaciones.
  - También permite búsquedas manuales directas desde su propia interfaz si se necesita localizar algo puntual.

### 3.4. Radarr — Automatización de películas
- **Rol:** Gestiona la colección de **películas**. Cuando recibe una película (desde Seerr o añadida manualmente), busca versiones que cumplan el perfil de calidad e idioma elegido, controla la descarga, renombra el archivo con formato estándar compatible con Jellyfin (`Título (Año)/Título (Año).mkv`), y vigila si sale una versión de mejor calidad (por ejemplo, pasar de 720p a 1080p) si así se configura.
- **Relación con el resto:**
  - Recibe peticiones de **Seerr** e indexadores de **Prowlarr**.
  - Envía descargas a **qBittorrent** con la categoría `movies`.
  - Al finalizar la descarga, crea un **hardlink** (enlace duro) en `/data/library/movies` sin duplicar espacio en disco, manteniendo el archivo original intacto en descargas para poder seguir compartiendo (*seeding*).
  - Notifica a **Jellyfin** y expone el catálogo a **Bazarr**.

### 3.5. Sonarr — Automatización de series
- **Rol:** Es el equivalente de Radarr especializado en **series de televisión**. Entiende temporadas, episodios, fechas de emisión y calendarios: si una serie está en emisión, Sonarr descarga automáticamente cada nuevo capítulo en cuanto sale, lo organiza en carpetas por temporada (`Serie/Season 01/Serie - S01E01.mkv`) y lo deja listo para ver.
- **Relación con el resto:**
  - Recibe peticiones de **Seerr** e indexadores de **Prowlarr**.
  - Envía descargas a **qBittorrent** con la categoría `tv`.
  - Crea **hardlinks** en `/data/library/tv`, avisa a **Jellyfin** y expone las series a **Bazarr**.

### 3.6. qBittorrent — Cliente de descargas BitTorrent
- **Rol:** Ejecuta las descargas reales de los archivos que le solicitan Radarr y Sonarr.
- **Organización por categorías:** Utiliza *Torrent Management Mode: Automatic* con dos categorías dedicadas:
  - `movies` → guarda en `/data/downloads/movies`
  - `tv` → guarda en `/data/downloads/tv`
- **Relación con el resto:**
  - No interactúa directamente con Jellyfin ni con Seerr; trabaja bajo las órdenes de **Radarr** y **Sonarr** y deposita los archivos en la misma raíz de almacenamiento para permitir *hardlinks* instantáneos.

### 3.7. Bazarr — Gestor automático de subtítulos
- **Rol:** Acompaña a Radarr y Sonarr encargándose exclusivamente de los **subtítulos**. Analiza qué películas y episodios carecen de subtítulos en los idiomas configurados (p. ej. `Español`), los busca en proveedores externos (como OpenSubtitles.com, Subdl o Podnapisi) y guarda el archivo `.srt` junto al vídeo con el nombre exacto que espera Jellyfin.
- **Relación con el resto:**
  - Lee el catálogo y rutas directamente desde **Radarr** y **Sonarr** (compartiendo la misma ruta `/data/library`, sin requerir traducciones de ruta).
  - Escribe los subtítulos en `/home/jesus/media/library/{movies,tv}`, donde **Jellyfin** los detecta automáticamente.

### 3.8. Capa de gobierno y despliegue: GitHub + Kustomize + Argo CD
Aunque no intervienen en la reproducción de vídeo, son piezas funcionales clave de la plataforma:
- **GitHub (`jihernrod/multimedia`):** Única fuente de verdad de toda la infraestructura declarada en YAML.
- **Kustomize:** Empaqueta y combina todos los manifiestos de `k8s/` de forma limpia y reproducible sin duplicar código.
- **Argo CD:** Vigila continuamente la rama `main` del repositorio y mantiene el clúster sincronizado con lo definido en Git (despliegue automático, autorreparación ante cambios manuales y limpieza de recursos eliminados).

---

## 4. Resumen de interacción diaria del usuario

| Tarea | Aplicación a usar | Frecuencia |
| :--- | :--- | :--- |
| Pedir una película o serie nueva | **Seerr** | Habitual |
| Ver películas y series en la TV | **Jellyfin** (Google TV) | Habitual |
| Consultar progreso de descargas | **qBittorrent** o *Activity* en **Radarr/Sonarr** | Ocasional |
| Añadir/cambiar indexadores | **Prowlarr** | Puntual |
| Ajustar perfiles de calidad o idiomas | **Radarr / Sonarr / Bazarr** | Puntual |
| Actualizar versiones o añadir servicios | **Git (`k8s/`) → Argo CD** | Mantenimiento |
