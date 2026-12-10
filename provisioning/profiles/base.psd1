# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS profile "base" (W1): privacy by default, Copilot and Recall out, Explorer defaults,
# Windows Update behaviour and branding. Every setting uses a documented policy, a documented
# user setting or a supported Windows component; nothing patches system files.
#
# Fields: Id, Type, Description (en), Explain (es, didactic mode), Linux (equivalent concept),
# optional Editions (Home|Pro|Enterprise|Education) and, for Registry, Hive (Machine|User), Path
# (relative to the hive), Name, Kind (DWord|QWord|String|ExpandString), Value, ValueByEdition.
# Tokens: {GuildaData} = %ProgramData%\GuildaOS.
@{
    Description = 'GuildaOS base layer: privacy, AI features off, Explorer, Windows Update, branding.'
    Version     = '1.0.0'
    Includes    = @()
    Settings    = @(
        # ---------------------------------------------------------------- privacy -----------
        @{
            Id = 'privacy.diagnostic-data'; Type = 'Registry'; Hive = 'Machine'
            Path = 'SOFTWARE\Policies\Microsoft\Windows\DataCollection'; Name = 'AllowTelemetry'; Kind = 'DWord'
            Value = 1; ValueByEdition = @{ Enterprise = 0; Education = 0 }
            Description = 'Minimum diagnostic data the edition allows (Pro: Required = 1; Enterprise/Education: Security = 0).'
            Explain = 'Política "Permitir datos de diagnóstico": nivel mínimo que admite la edición.'
            Linux = 'Ubuntu: desinstalar/desactivar ubuntu-report, apport y popularity-contest.'
        }
        @{
            Id = 'privacy.feedback-notifications'; Type = 'Registry'; Hive = 'Machine'
            Path = 'SOFTWARE\Policies\Microsoft\Windows\DataCollection'; Name = 'DoNotShowFeedbackNotifications'; Kind = 'DWord'; Value = 1
            Description = 'Do not show Windows feedback requests.'
            Explain = 'Sin peticiones de opinión del Centro de comentarios.'
            Linux = 'No hay equivalente: las distribuciones no piden valoraciones.'
        }
        @{
            Id = 'privacy.tailored-experiences'; Type = 'Registry'; Hive = 'User'
            Path = 'SOFTWARE\Policies\Microsoft\Windows\CloudContent'; Name = 'DisableTailoredExperiencesWithDiagnosticData'; Kind = 'DWord'; Value = 1
            Description = 'No tailored experiences based on diagnostic data.'
            Explain = 'Sin sugerencias ni anuncios personalizados con tus datos de diagnóstico.'
            Linux = 'Sin equivalente.'
        }
        @{
            Id = 'privacy.advertising-id'; Type = 'Registry'; Hive = 'Machine'
            Path = 'SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo'; Name = 'DisabledByGroupPolicy'; Kind = 'DWord'; Value = 1
            Description = 'Turn off the advertising ID.'
            Explain = 'Desactiva el identificador de publicidad que las apps usan para perfilarte.'
            Linux = 'Sin equivalente.'
        }
        @{
            Id = 'privacy.consumer-features'; Type = 'Registry'; Hive = 'Machine'; Editions = @('Enterprise', 'Education')
            Path = 'SOFTWARE\Policies\Microsoft\Windows\CloudContent'; Name = 'DisableWindowsConsumerFeatures'; Kind = 'DWord'; Value = 1
            Description = 'Turn off Microsoft consumer experiences (auto-installed suggested apps). Honoured only on Enterprise/Education.'
            Explain = 'Evita que Windows instale apps "sugeridas". En Pro esta política se ignora; ahí lo cubren los ajustes de ContentDeliveryManager.'
            Linux = 'Sin equivalente (no se instalan apps sin pedirlo).'
        }
        @{
            Id = 'privacy.silent-app-installs'; Type = 'Registry'; Hive = 'User'
            Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'SilentInstalledAppsEnabled'; Kind = 'DWord'; Value = 0
            Description = 'No silent installation of suggested apps for the user.'
            Explain = 'Ajuste de usuario: Windows deja de instalar apps promocionadas en tu cuenta.'
            Linux = 'Sin equivalente.'
        }
        @{
            Id = 'privacy.start-suggestions'; Type = 'Registry'; Hive = 'User'
            Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'SubscribedContent-338388Enabled'; Kind = 'DWord'; Value = 0
            Description = 'No app suggestions in Start.'
            Explain = 'Quita las sugerencias de apps del menú Inicio.'
            Linux = 'KDE: sin equivalente; el lanzador no muestra publicidad.'
        }
        @{
            Id = 'privacy.tips'; Type = 'Registry'; Hive = 'User'
            Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'SubscribedContent-338389Enabled'; Kind = 'DWord'; Value = 0
            Description = 'No tips, tricks and suggestions notifications.'
            Explain = 'Sin notificaciones de "consejos y trucos".'
            Linux = 'Sin equivalente.'
        }
        @{
            Id = 'privacy.settings-suggestions'; Type = 'Registry'; Hive = 'User'
            Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'; Name = 'SubscribedContent-338393Enabled'; Kind = 'DWord'; Value = 0
            Description = 'No suggested content in the Settings app.'
            Explain = 'Sin contenido sugerido dentro de Configuración.'
            Linux = 'Sin equivalente.'
        }
        @{
            Id = 'privacy.start-recommendations'; Type = 'Registry'; Hive = 'User'
            Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'Start_IrisRecommendations'; Kind = 'DWord'; Value = 0
            Description = 'No promotional recommendations (tips, new apps) in Start.'
            Explain = 'Quita las recomendaciones promocionales del Inicio (tus archivos recientes siguen).'
            Linux = 'Sin equivalente.'
        }
        @{
            Id = 'privacy.activity-history-publish'; Type = 'Registry'; Hive = 'Machine'
            Path = 'SOFTWARE\Policies\Microsoft\Windows\System'; Name = 'PublishUserActivities'; Kind = 'DWord'; Value = 0
            Description = 'Do not record activity history.'
            Explain = 'No guarda el historial de actividad (apps y documentos que abres).'
            Linux = 'KDE: desactivar "Recordar actividad" (kactivitymanagerd).'
        }
        @{
            Id = 'privacy.activity-history-upload'; Type = 'Registry'; Hive = 'Machine'
            Path = 'SOFTWARE\Policies\Microsoft\Windows\System'; Name = 'UploadUserActivities'; Kind = 'DWord'; Value = 0
            Description = 'Do not upload activity history.'
            Explain = 'Tampoco lo sube a la nube.'
            Linux = 'Sin equivalente.'
        }
        @{
            Id = 'privacy.search-web-suggestions'; Type = 'Registry'; Hive = 'User'
            Path = 'SOFTWARE\Policies\Microsoft\Windows\Explorer'; Name = 'DisableSearchBoxSuggestions'; Kind = 'DWord'; Value = 1
            Description = 'Start search does not query the web (Bing).'
            Explain = 'La búsqueda del Inicio solo busca en el equipo, no en Bing.'
            Linux = 'KRunner: desactivar los plugins web.'
        }
        @{
            Id = 'privacy.widgets'; Type = 'Registry'; Hive = 'Machine'
            Path = 'SOFTWARE\Policies\Microsoft\Dsh'; Name = 'AllowNewsAndInterests'; Kind = 'DWord'; Value = 0
            Description = 'Turn off Widgets (news and interests).'
            Explain = 'Desactiva el panel de Widgets con noticias.'
            Linux = 'Plasma: quitar el widget de noticias, si lo hubiera.'
        }

        # ---------------------------------------------------------------- languages ----------
        @{
            Id = 'language.es-es'; Type = 'LanguagePack'; Language = 'es-ES'
            Description = 'Spanish (Spain) language pack.'
            Explain = 'Paquete de idioma castellano (idioma por defecto de GuildaOS).'
            Linux = 'apt install language-pack-es; localectl set-locale.'
        }
        @{
            Id = 'language.ca-es'; Type = 'LanguagePack'; Language = 'ca-ES'
            Description = 'Catalan language pack (a LIP on top of es-ES).'
            Explain = 'Paquete de idioma catalán (se instala sobre la base es-ES).'
            Linux = 'apt install language-pack-ca.'
        }
        @{
            Id = 'language.en-us'; Type = 'LanguagePack'; Language = 'en-US'
            Description = 'English (United States) language pack.'
            Explain = 'Paquete de idioma inglés.'
            Linux = 'apt install language-pack-en.'
        }

        # ---------------------------------------------------------------- AI features --------
        @{
            Id = 'ai.recall-availability'; Type = 'Registry'; Hive = 'Machine'
            Path = 'SOFTWARE\Policies\Microsoft\Windows\WindowsAI'; Name = 'AllowRecallEnablement'; Kind = 'DWord'; Value = 0
            Description = 'Recall is not available (Policy CSP WindowsAI/AllowRecallEnablement).'
            Explain = 'Recall no se puede activar (24H2 con KB5055627 o posterior).'
            Linux = 'Sin equivalente.'
        }
        @{
            Id = 'ai.recall-snapshots'; Type = 'Registry'; Hive = 'Machine'
            Path = 'SOFTWARE\Policies\Microsoft\Windows\WindowsAI'; Name = 'DisableAIDataAnalysis'; Kind = 'DWord'; Value = 1
            Description = 'No Recall snapshots; existing ones are deleted (WindowsAI/DisableAIDataAnalysis).'
            Explain = 'Recall no guarda capturas de pantalla y borra las que hubiera.'
            Linux = 'Sin equivalente.'
        }
        @{
            Id = 'ai.recall-component'; Type = 'OptionalFeature'; FeatureName = 'Recall'; State = 'Disabled'
            Description = 'Disable the Recall optional component where present.'
            Explain = 'Desactiva el componente opcional Recall (solo existe en equipos Copilot+).'
            Linux = 'Desinstalar un paquete: apt remove.'
        }
        @{
            Id = 'ai.copilot-remove-policy'; Type = 'Registry'; Hive = 'User'; Editions = @('Pro', 'Enterprise', 'Education')
            Path = 'SOFTWARE\Policies\Microsoft\Windows\WindowsAI'; Name = 'RemoveMicrosoftCopilotApp'; Kind = 'DWord'; Value = 1
            Description = 'Policy "Remove Microsoft Copilot app" (April 2026). Windows uninstalls the app once its conditions are met.'
            Explain = 'Política oficial para quitar la app Copilot; Windows la aplica cuando lleva 28 días sin usarse.'
            Linux = 'Sin equivalente.'
        }
        @{
            Id = 'ai.copilot-hide'; Type = 'Registry'; Hive = 'User'
            Path = 'SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot'; Name = 'TurnOffWindowsCopilot'; Kind = 'DWord'; Value = 1
            Description = 'Turn off Windows Copilot integration (legacy policy, still honoured for the shell entry points).'
            Explain = 'Oculta los accesos a Copilot del shell.'
            Linux = 'Sin equivalente.'
        }
        @{
            Id = 'ai.copilot-taskbar-button'; Type = 'Registry'; Hive = 'User'
            Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'ShowCopilotButton'; Kind = 'DWord'; Value = 0
            Description = 'Hide the Copilot taskbar button.'
            Explain = 'Quita el botón de Copilot de la barra de tareas.'
            Linux = 'Plasma: quitar un applet del panel.'
        }
        @{
            Id = 'ai.copilot-app'; Type = 'AppxPackage'; Name = 'Microsoft.Copilot'; State = 'Absent'
            Description = 'Remove the Copilot app now (the policy above keeps it away).'
            Explain = 'Desinstala ya la app Copilot (Appx) para todos los usuarios. Se puede reinstalar desde la Store.'
            Linux = 'apt remove <paquete>.'
        }

        # ---------------------------------------------------------------- debloat (Store-reinstallable) --
        @{ Id = 'debloat.bing-news'; Type = 'AppxPackage'; Name = 'Microsoft.BingNews'; Description = 'Remove Microsoft News.'; Explain = 'Quita la app Noticias.'; Linux = 'apt remove.' }
        @{ Id = 'debloat.bing-weather'; Type = 'AppxPackage'; Name = 'Microsoft.BingWeather'; Description = 'Remove MSN Weather.'; Explain = 'Quita la app El Tiempo.'; Linux = 'apt remove.' }
        @{ Id = 'debloat.bing-search'; Type = 'AppxPackage'; Name = 'Microsoft.BingSearch'; Description = 'Remove the Bing Search app.'; Explain = 'Quita la app de búsqueda de Bing.'; Linux = 'apt remove.' }
        @{ Id = 'debloat.solitaire'; Type = 'AppxPackage'; Name = 'Microsoft.MicrosoftSolitaireCollection'; Description = 'Remove Solitaire Collection (ad-supported).'; Explain = 'Quita el Solitario (con anuncios).'; Linux = 'apt remove.' }
        @{ Id = 'debloat.clipchamp'; Type = 'AppxPackage'; Name = 'Clipchamp.Clipchamp'; Description = 'Remove Clipchamp.'; Explain = 'Quita Clipchamp.'; Linux = 'apt remove.' }
        @{ Id = 'debloat.teams-consumer'; Type = 'AppxPackage'; Name = 'MSTeams'; Description = 'Remove Teams (consumer).'; Explain = 'Quita Teams personal.'; Linux = 'apt remove.' }
        @{ Id = 'debloat.feedback-hub'; Type = 'AppxPackage'; Name = 'Microsoft.WindowsFeedbackHub'; Description = 'Remove Feedback Hub.'; Explain = 'Quita el Centro de comentarios.'; Linux = 'apt remove.' }
        @{ Id = 'debloat.office-hub'; Type = 'AppxPackage'; Name = 'Microsoft.MicrosoftOfficeHub'; Description = 'Remove the Microsoft 365 promotional app.'; Explain = 'Quita la app promocional de Microsoft 365; las apps de verdad las instala el perfil office (W2).'; Linux = 'apt remove.' }

        # ---------------------------------------------------------------- Explorer & theme ----
        @{
            Id = 'explorer.show-extensions'; Type = 'Registry'; Hive = 'User'
            Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'HideFileExt'; Kind = 'DWord'; Value = 0
            Description = 'Show file extensions.'
            Explain = 'Muestra las extensiones: evita engaños como factura.pdf.exe.'
            Linux = 'Dolphin las muestra siempre.'
        }
        @{
            Id = 'explorer.full-path'; Type = 'Registry'; Hive = 'User'
            Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\CabinetState'; Name = 'FullPath'; Kind = 'DWord'; Value = 1
            Description = 'Show the full path in the title bar.'
            Explain = 'Muestra la ruta completa en la barra de título.'
            Linux = 'Dolphin: "Mostrar la ruta completa en la barra de título".'
        }
        @{
            Id = 'explorer.open-this-pc'; Type = 'Registry'; Hive = 'User'
            Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'LaunchTo'; Kind = 'DWord'; Value = 1
            Description = 'Explorer opens "This PC".'
            Explain = 'El Explorador abre "Este equipo" en lugar de "Inicio".'
            Linux = 'Dolphin: carpeta de inicio configurable.'
        }
        @{
            Id = 'theme.apps-dark'; Type = 'Registry'; Hive = 'User'
            Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize'; Name = 'AppsUseLightTheme'; Kind = 'DWord'; Value = 0
            Description = 'Dark mode for apps.'
            Explain = 'Modo oscuro para las apps (a juego con el fondo de GuildaOS).'
            Linux = 'Plasma: esquema de color Breeze Dark.'
        }
        @{
            Id = 'theme.system-dark'; Type = 'Registry'; Hive = 'User'
            Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize'; Name = 'SystemUsesLightTheme'; Kind = 'DWord'; Value = 0
            Description = 'Dark mode for Windows (taskbar, Start).'
            Explain = 'Modo oscuro para la barra de tareas y el Inicio.'
            Linux = 'Plasma: tema global oscuro.'
        }

        # ---------------------------------------------------------------- Windows Update -------
        @{
            Id = 'wu.active-hours-enable'; Type = 'Registry'; Hive = 'Machine'
            Path = 'SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'; Name = 'SetActiveHours'; Kind = 'DWord'; Value = 1
            Description = 'Enforce active hours (no restarts during them).'
            Explain = 'Horas activas fijas: Windows no reinicia en ese horario.'
            Linux = 'unattended-upgrades: Automatic-Reboot-Time.'
        }
        @{
            Id = 'wu.active-hours-start'; Type = 'Registry'; Hive = 'Machine'
            Path = 'SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'; Name = 'ActiveHoursStart'; Kind = 'DWord'; Value = 8
            Description = 'Active hours start at 08:00.'
            Explain = 'Empiezan a las 8:00.'
            Linux = '-'
        }
        @{
            Id = 'wu.active-hours-end'; Type = 'Registry'; Hive = 'Machine'
            Path = 'SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'; Name = 'ActiveHoursEnd'; Kind = 'DWord'; Value = 23
            Description = 'Active hours end at 23:00 (max range is 18 h).'
            Explain = 'Terminan a las 23:00 (el máximo son 18 horas).'
            Linux = '-'
        }
        @{
            Id = 'wu.no-auto-restart-signed-in'; Type = 'Registry'; Hive = 'Machine'
            Path = 'SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'; Name = 'NoAutoRebootWithLoggedOnUsers'; Kind = 'DWord'; Value = 1
            Description = 'No automatic restart while a user is signed in.'
            Explain = 'No reinicia solo mientras hay una sesión abierta.'
            Linux = 'unattended-upgrades: Automatic-Reboot-WithUsers "false".'
        }

        # ---------------------------------------------------------------- branding -------------
        @{
            Id = 'branding.file-wallpaper'; Type = 'File'; Source = 'branding/generated/wallpaper.jpg'; Destination = '{GuildaData}\branding\wallpaper.jpg'
            Description = 'Install the GuildaOS wallpaper.'
            Explain = 'Copia el fondo a %ProgramData%\GuildaOS\branding.'
            Linux = '/usr/share/wallpapers/GuildaOS.'
        }
        @{
            Id = 'branding.file-oem-logo'; Type = 'File'; Source = 'branding/generated/oem-logo.bmp'; Destination = '{GuildaData}\branding\oem-logo.bmp'
            Description = 'Install the OEM logo (120x120 BMP).'
            Explain = 'Copia el logo (BMP de 120x120, el formato que exige Windows).'
            Linux = '/usr/share/pixmaps.'
        }
        @{
            Id = 'branding.file-icon'; Type = 'File'; Source = 'branding/generated/guilda.ico'; Destination = '{GuildaData}\branding\guilda.ico'
            Description = 'Install the GuildaOS icon.'
            Explain = 'Copia el icono para accesos directos y apps.'
            Linux = '/usr/share/icons/hicolor.'
        }
        @{
            Id = 'branding.wallpaper'; Type = 'Registry'; Hive = 'User'
            Path = 'Control Panel\Desktop'; Name = 'Wallpaper'; Kind = 'String'; Value = '{GuildaData}\branding\wallpaper.jpg'
            Description = 'Default desktop wallpaper (users can change it).'
            Explain = 'Fondo de escritorio por defecto; cada usuario puede cambiarlo.'
            Linux = 'plasma-apply-wallpaperimage.'
        }
        @{
            Id = 'branding.wallpaper-style'; Type = 'Registry'; Hive = 'User'
            Path = 'Control Panel\Desktop'; Name = 'WallpaperStyle'; Kind = 'String'; Value = '10'
            Description = 'Wallpaper fit: Fill.'
            Explain = 'Ajuste "Rellenar".'
            Linux = '-'
        }
        @{
            Id = 'branding.lockscreen'; Type = 'Registry'; Hive = 'Machine'; Editions = @('Enterprise', 'Education')
            Path = 'SOFTWARE\Policies\Microsoft\Windows\Personalization'; Name = 'LockScreenImage'; Kind = 'String'; Value = '{GuildaData}\branding\wallpaper.jpg'
            Description = 'Lock screen image. The policy is honoured only on Enterprise/Education; Pro needs MDM, so it is skipped there.'
            Explain = 'Imagen de la pantalla de bloqueo. En Pro no hay método soportado sin MDM, así que se omite.'
            Linux = 'SDDM/KScreenLocker: fondo configurable.'
        }
        @{
            Id = 'branding.oem-logo'; Type = 'Registry'; Hive = 'Machine'
            Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\OEMInformation'; Name = 'Logo'; Kind = 'String'; Value = '{GuildaData}\branding\oem-logo.bmp'
            Description = 'Logo shown in Settings > System > About.'
            Explain = 'Logo en Configuración > Sistema > Información.'
            Linux = '/etc/os-release (LOGO=).'
        }
        @{
            Id = 'branding.oem-manufacturer'; Type = 'Registry'; Hive = 'Machine'
            Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\OEMInformation'; Name = 'Manufacturer'; Kind = 'String'; Value = 'GuildaOS (customization layer for Windows 11)'
            Description = 'Support section label in About. Replaces the PC maker text (kept in the journal; undo restores it).'
            Explain = 'Texto de la sección Soporte. Sustituye el del fabricante del PC (se restaura con -Undo).'
            Linux = '/etc/os-release (NAME=, PRETTY_NAME=).'
        }
    )
}
