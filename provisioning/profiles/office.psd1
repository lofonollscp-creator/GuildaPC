# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS profile "office" (W2, spec 7.3): Microsoft 365 Apps, PDF and graphics.
# Microsoft 365 Apps for enterprise (owner's licence, E3/E5/A3) is installed with the Office
# Deployment Tool. Nothing is activated or bypassed: you sign in with your work or school account.
# The privacy policies below are documented for Microsoft 365 Apps for enterprise.
@{
    Description = 'GuildaOS office: Microsoft 365 Apps for enterprise, SumatraPDF, GIMP, Inkscape; LibreOffice and others optional.'
    Version     = '1.0.0'
    Includes    = @()
    Settings    = @(
        # ---------------------------------------------------------------- Microsoft 365 -----
        @{
            Id = 'office.m365-apps'; Type = 'OfficeC2R'; ProductId = 'O365ProPlusRetail'; Channel = 'Current'
            Languages = @('es-es', 'en-us', 'ca-es')
            ExcludeApps = @('Groove', 'Lync', 'Bing', 'Teams', 'Publisher')
            Description = 'Microsoft 365 Apps for enterprise, 64-bit, Current Channel; es-ES (primary), en-US and ca-ES; no Skype for Business, Teams, Bing or Publisher (retired).'
            Explain = 'Word, Excel, PowerPoint, Outlook, OneNote y Access con la Office Deployment Tool. Se activa al iniciar sesión con tu cuenta de trabajo o centro educativo.'
            Linux = 'LibreOffice; Microsoft 365 solo en la web.'
        }
        @{ Id = 'office.diagnostic-data'; Type = 'Registry'; Hive = 'User'; Path = 'SOFTWARE\Policies\Microsoft\office\common\clienttelemetry'; Name = 'SendTelemetry'; Kind = 'DWord'; Value = 3
            Description = 'Office: send no diagnostic data (policy "Configure the level of client software diagnostic data", 3 = Neither).'; Explain = 'Office no envía datos de diagnóstico.'; Linux = 'LibreOffice no envía telemetría.' }
        @{ Id = 'office.optional-connected-experiences'; Type = 'Registry'; Hive = 'User'; Path = 'SOFTWARE\Policies\Microsoft\office\16.0\common\privacy'; Name = 'controllerconnectedservicesenabled'; Kind = 'DWord'; Value = 2
            Description = 'Office: optional connected experiences off (2 = disabled). Co-authoring and other required services keep working.'; Explain = 'Desactiva las experiencias conectadas opcionales (p. ej. mapas en Excel, plantillas online). El guardado en OneDrive y la coautoría siguen.'; Linux = 'Sin equivalente.' }
        @{ Id = 'office.feedback-off'; Type = 'Registry'; Hive = 'User'; Path = 'SOFTWARE\Policies\Microsoft\office\16.0\common\feedback'; Name = 'enabled'; Kind = 'DWord'; Value = 0
            Description = 'Office: no "Send feedback to Microsoft".'; Explain = 'Sin el botón de enviar comentarios a Microsoft.'; Linux = 'Sin equivalente.' }
        @{ Id = 'office.surveys-off'; Type = 'Registry'; Hive = 'User'; Path = 'SOFTWARE\Policies\Microsoft\office\16.0\common\feedback'; Name = 'surveyenabled'; Kind = 'DWord'; Value = 0
            Description = 'Office: no in-product surveys.'; Explain = 'Sin encuestas dentro de las apps.'; Linux = 'Sin equivalente.' }

        # ---------------------------------------------------------------- PDF & graphics ----
        @{ Id = 'office.sumatrapdf'; Type = 'WinGetPackage'; PackageId = 'SumatraPDF.SumatraPDF'
            Description = 'SumatraPDF reader (PDF, ePub, CBZ).'; Explain = 'Lector de PDF ligero.'; Linux = 'Okular.' }
        @{ Id = 'office.gimp'; Type = 'WinGetPackage'; PackageId = 'GIMP.GIMP.3'
            Description = 'GIMP 3 image editor.'; Explain = 'Editor de imágenes GIMP.'; Linux = 'apt install gimp.' }
        @{ Id = 'office.inkscape'; Type = 'WinGetPackage'; PackageId = 'Inkscape.Inkscape'
            Description = 'Inkscape vector graphics editor.'; Explain = 'Editor de gráficos vectoriales (SVG).'; Linux = 'apt install inkscape.' }
        @{ Id = 'office.libreoffice'; Type = 'WinGetPackage'; PackageId = 'TheDocumentFoundation.LibreOffice'; Optional = $true
            Description = 'LibreOffice (optional, next to Microsoft 365).'; Explain = 'LibreOffice, por si necesitas ODF o trabajar sin cuenta (opcional).'; Linux = 'apt install libreoffice libreoffice-l10n-es libreoffice-l10n-ca.' }
        @{ Id = 'office.krita'; Type = 'WinGetPackage'; PackageId = 'KDE.Krita'; Optional = $true
            Description = 'Krita digital painting (optional).'; Explain = 'Pintura digital (opcional).'; Linux = 'apt install krita.' }
        @{ Id = 'office.scribus'; Type = 'WinGetPackage'; PackageId = 'Scribus.Scribus'; Optional = $true
            Description = 'Scribus desktop publishing (optional; replaces the retired Publisher).'; Explain = 'Maquetación (opcional; sustituye a Publisher, retirado en 2026).'; Linux = 'apt install scribus.' }
        @{ Id = 'office.obsidian'; Type = 'WinGetPackage'; PackageId = 'Obsidian.Obsidian'; Scope = 'Any'; Optional = $true
            Description = 'Obsidian notes (optional, proprietary freeware).'; Explain = 'Notas en Markdown (opcional, gratuito pero no libre).'; Linux = 'AppImage o Flatpak.' }
        @{ Id = 'office.joplin'; Type = 'WinGetPackage'; PackageId = 'Joplin.Joplin'; Scope = 'Any'; Optional = $true
            Description = 'Joplin notes (optional, open source).'; Explain = 'Notas en Markdown, libre (opcional).'; Linux = 'AppImage o Flatpak.' }
    )
}
