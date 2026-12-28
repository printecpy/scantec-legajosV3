<#
  SCANTEC - Pruebas de la fase B (separacion de funciones: el rol 1 administra pero no ve contenido)
  ------------------------------------------------------------------------------------------------
  Uso (desde la raiz del proyecto):
    powershell -ExecutionPolicy Bypass -File .\tools\prueba_fase_b.ps1
  Prueba 6 (despues de quitarle al rol 2 el tipo del legajo de prueba):
    powershell -ExecutionPolicy Bypass -File .\tools\prueba_fase_b.ps1 -Prueba6

  El script pregunta usuarios, claves e id de prueba. Cualquier usuario se puede omitir con Enter.
  Las claves se piden ocultas, no se muestran ni se guardan en el reporte.
  Cada usuario intenta iniciar sesion UNA sola vez (para no bloquearlo por intentos fallidos).
  IMPORTANTE: cerra la sesion de esos usuarios en el navegador antes de correrlo (sesion duplicada).

  Resultado: en pantalla, en tools\reportes\ y en el portapapeles.
  Estados: OK | FALLA = corregir | AVISO = revisar a mano | OMITIDA = faltaron datos
#>
param(
    [string]$BaseUrl = "https://localhost:8882/scantec-legajosv3",
    [switch]$Prueba6,
    [switch]$ProbarEliminarApi
)

$Raiz = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$BaseUrl = $BaseUrl.TrimEnd('/')
$tmpDir = Join-Path $env:TEMP ("scantec_faseb_" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmpDir | Out-Null
$inicio = Get-Date

$resultados = New-Object System.Collections.Generic.List[object]
function Agregar([string]$Area, [string]$Estado, [string]$Detalle) {
    $resultados.Add([pscustomobject]@{ Area = $Area; Estado = $Estado; Detalle = $Detalle })
    $color = @{ OK = 'Green'; FALLA = 'Red'; AVISO = 'Yellow'; OMITIDA = 'DarkGray' }[$Estado]
    Write-Host ("  [{0}] {1}: {2}" -f $Estado, $Area, $Detalle) -ForegroundColor $color
}

# ---------------------------------------------------------------- utilidades
function Pedir([string]$Texto, [string]$Defecto = '') {
    $etiqueta = if ($Defecto -ne '') { "$Texto [$Defecto]" } else { "$Texto (Enter = omitir)" }
    $v = Read-Host $etiqueta
    if ([string]::IsNullOrWhiteSpace($v)) { return $Defecto }
    return $v.Trim()
}
function PedirClave([string]$Usuario) {
    $s = Read-Host "  Clave de $Usuario" -AsSecureString
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}
function ArchivoTemporal([string]$Contenido) {
    $f = Join-Path $tmpDir ([guid]::NewGuid().ToString('N') + '.tmp')
    [IO.File]::WriteAllText($f, $Contenido, (New-Object Text.UTF8Encoding($false)))
    return $f
}

# Hace la peticion con curl y devuelve codigo, tipo de contenido, redireccion y cuerpo (si es texto)
function Http {
    param([string]$Ruta, [string]$Metodo = 'GET', [string]$Jar = '', [string]$Token = '', [string[]]$Datos = @())
    $salida = Join-Path $tmpDir ([guid]::NewGuid().ToString('N') + '.out')
    $a = @('-s', '-k', '--max-time', '120', '-o', $salida, '-w', '%{http_code}|%{content_type}|%{redirect_url}', '-X', $Metodo)
    if ($Jar -ne '')   { $a += @('-b', $Jar, '-c', $Jar) }
    if ($Token -ne '') { $a += @('-H', "Authorization: Bearer $Token") }
    if ($Datos.Count -gt 0) { $a += $Datos }
    $a += ($BaseUrl + '/' + $Ruta.TrimStart('/'))
    $w = (& curl.exe @a 2>$null | Out-String).Trim()
    $p = $w -split '\|', 3
    $r = [pscustomobject]@{
        Code  = [int]($(if ($p[0] -match '^\d+$') { $p[0] } else { 0 }))
        Tipo  = $(if ($p.Count -gt 1) { $p[1] } else { '' })
        Redir = $(if ($p.Count -gt 2) { $p[2] } else { '' })
        Texto = ''
        Bytes = 0
    }
    if (Test-Path $salida) {
        $r.Bytes = (Get-Item $salida).Length
        if ($r.Tipo -notmatch 'pdf|zip|octet') { $r.Texto = [IO.File]::ReadAllText($salida, [Text.Encoding]::UTF8) }
        Remove-Item $salida -Force -ErrorAction SilentlyContinue
    }
    return $r
}
function Resumen($r) {
    $d = "HTTP $($r.Code)"
    if ($r.Tipo)  { $d += ", $($r.Tipo.Split(';')[0])" }
    if ($r.Redir) { $d += ", redirige a " + $r.Redir.Replace($BaseUrl, '') }
    return $d
}
function Json($r) { try { return ($r.Texto | ConvertFrom-Json) } catch { return $null } }
# Lee el mensaje de SweetAlert (setAlert) que muestra la pagina siguiente a una redireccion
function MensajeAlerta([string]$Jar, [string]$Redir) {
    $ruta = if ($Redir) { $Redir.Replace($BaseUrl, '') } else { '' }
    $pag = Http -Ruta $ruta -Jar $Jar
    # home.php usa text: '...'; el resto de las pantallas (header.php) usa text: "..." en JSON
    $m = [regex]::Match($pag.Texto, 'text:\s*(?:''([^'']*)''|"((?:[^"\\]|\\.)*)")')
    if (-not $m.Success) { return '' }
    $v = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
    try { $v = [regex]::Unescape($v) } catch { }
    return $v.Trim()
}

# ---------------------------------------------------------------- sesion web
function LoginWeb([string]$Usuario, [string]$Clave) {
    $jar = Join-Path $tmpDir ([guid]::NewGuid().ToString('N') + '.jar')
    Http -Ruta '' -Jar $jar | Out-Null
    $fClave = ArchivoTemporal $Clave
    $r = Http -Ruta 'Usuarios/login' -Metodo 'POST' -Jar $jar -Datos @('--data-urlencode', "usuario=$Usuario", '--data-urlencode', "clave@$fClave")
    Remove-Item $fClave -Force -ErrorAction SilentlyContinue
    $destino = $r.Redir.Replace($BaseUrl, '').Trim('/')
    if ($r.Redir -eq '' -or $destino -eq '') {
        $msg = MensajeAlerta $jar ''
        if ($msg -eq '') { $msg = "sin mensaje del sistema ($(Resumen $r))" }
        return @{ Ok = $false; Motivo = "mensaje del sistema: '$msg'" }
    }
    if ($destino -match 'sesion_duplicada') { return @{ Ok = $false; Motivo = 'tiene una sesion abierta (cerrala en el navegador y volve a correr)' } }
    return @{ Ok = $true; Jar = $jar; Destino = $destino }
}
function LogoutWeb([string]$Jar) { if ($Jar) { Http -Ruta 'usuarios/salir' -Jar $Jar | Out-Null } }

# Legajo: denegado = redirige y la pagina siguiente muestra el mensaje generico
function ProbarLegajoWeb([string]$Area, [string]$Jar, [int]$IdLegajo, [bool]$DebeVer) {
    $r = Http -Ruta "legajos/armar_legajo?id_legajo=$IdLegajo" -Jar $Jar
    $denegado = $false
    $porModulo = $r.Code -in 301, 302, 303 -and $r.Redir -match 'dashboard'
    if ($porModulo) {
        # Sin permiso para el modulo/accion de Legajos: se rechaza antes de mirar el legajo
        if ($DebeVer) { Agregar $Area 'FALLA' "Sin permiso de modulo para abrir legajos (redirige al dashboard) y deberia ver el $IdLegajo" }
        else { Agregar $Area 'OK' "Legajo $IdLegajo rechazado: el rol no tiene permiso para el modulo de legajos" }
        return
    }
    if ($r.Code -in 301, 302, 303 -and $r.Redir) {
        $sig = Http -Ruta ($r.Redir.Replace($BaseUrl, '')) -Jar $Jar
        $denegado = $sig.Texto -match 'sin permisos de acceso|no tiene acceso|solo puede visualizar'
    }
    if ($DebeVer) {
        if ($r.Code -eq 200) { Agregar $Area 'OK' "Abre el legajo $IdLegajo (HTTP 200)" }
        elseif ($denegado)   { Agregar $Area 'FALLA' "Rechaza el legajo $IdLegajo y deberia verlo" }
        else                 { Agregar $Area 'AVISO' "Legajo $IdLegajo -> $(Resumen $r)" }
    } else {
        if ($denegado)          { Agregar $Area 'OK' "Legajo $IdLegajo rechazado con mensaje generico" }
        elseif ($r.Code -eq 200) { Agregar $Area 'FALLA' "Abre el legajo $IdLegajo y NO deberia verlo" }
        else                    { Agregar $Area 'AVISO' "Legajo $IdLegajo -> $(Resumen $r) (sin el mensaje esperado)" }
    }
}
function ProbarPdfLegajoWeb([string]$Area, [string]$Jar, [int]$IdLegajo, [bool]$DebeVer) {
    $r = Http -Ruta "legajos/ver_pdf_final/$IdLegajo" -Jar $Jar
    $esPdf = $r.Tipo -match 'pdf'
    if ($DebeVer) {
        if ($esPdf) { Agregar $Area 'OK' "PDF final del legajo $IdLegajo se abre" }
        else        { Agregar $Area 'AVISO' "PDF final del legajo $IdLegajo no se abrio -> $(Resumen $r) (puede no tener PDF final generado)" }
    } else {
        if ($esPdf) { Agregar $Area 'FALLA' "Entrega el PDF final del legajo $IdLegajo y NO deberia" }
        else        { Agregar $Area 'OK' "PDF final del legajo $IdLegajo no se entrega ($(Resumen $r))" }
    }
}
function ProbarExpedienteWeb([string]$Area, [string]$Jar, [int]$IdExp, [bool]$DebeVer) {
    $r = Http -Ruta "expedientes/expediente?id_expediente=$IdExp" -Jar $Jar
    $esPdf = $r.Tipo -match 'pdf'
    if ($DebeVer) {
        if ($esPdf) { Agregar $Area 'OK' "Expediente $IdExp se abre (PDF)" }
        else        { Agregar $Area 'FALLA' "Expediente $IdExp no se abre -> $(Resumen $r)" }
    } else {
        if ($esPdf) { Agregar $Area 'FALLA' "Entrega el PDF del expediente $IdExp y NO deberia" }
        elseif ($r.Texto -match 'Archivo no encontrado') { Agregar $Area 'OK' "Expediente $IdExp rechazado ('Archivo no encontrado')" }
        else { Agregar $Area 'AVISO' "Expediente $IdExp no se entrega, pero sin el mensaje esperado -> $(Resumen $r)" }
    }
}
# Descarga por lotes: necesita el token CSRF de la pantalla de lotes
function ProbarLoteWeb([string]$Area, [string]$Jar, [int]$IdLegajo, [bool]$DebeDescargar, [switch]$TokenFalso) {
    $pag = Http -Ruta 'legajos/lotes_legajos' -Jar $Jar
    $m = [regex]::Match($pag.Texto, 'name="token"\s+value="([^"]+)"')
    if (-not $m.Success -and -not $TokenFalso) {
        if ($DebeDescargar) { Agregar $Area 'AVISO' "No se pudo leer el token de lotes_legajos ($(Resumen $pag))" }
        else { Agregar $Area 'OK' "Sin acceso a la pantalla de lotes ($(Resumen $pag))" }
        return
    }
    $tok = if ($TokenFalso) { 'token_invalido_de_prueba' } else { $m.Groups[1].Value }
    $r = Http -Ruta 'legajos/procesar_lote_legajos' -Metodo 'POST' -Jar $Jar -Datos @(
        '--data-urlencode', "token=$tok", '--data-urlencode', 'accion_lote=descargar',
        '--data-urlencode', 'origen_lote=lotes_legajos', '--data-urlencode', "legajos[]=$IdLegajo")
    $esZip = $r.Tipo -match 'zip'
    if ($TokenFalso) {
        if ($r.Redir -match 'error=csrf') { Agregar $Area 'OK' 'Lote con token invalido rechazado (error=csrf)' }
        else { Agregar $Area 'FALLA' "Lote con token invalido NO rechazado -> $(Resumen $r)" }
    } elseif ($DebeDescargar) {
        if ($esZip) { Agregar $Area 'OK' "Descarga por lotes del legajo $IdLegajo entrega el ZIP" }
        else {
            $msg = MensajeAlerta $Jar $r.Redir
            Agregar $Area 'AVISO' "Descarga por lotes sin ZIP -> $(Resumen $r). Mensaje del sistema: '$msg'"
        }
    } else {
        if ($esZip) { Agregar $Area 'FALLA' "Descarga por lotes entrega ZIP con el legajo $IdLegajo y NO deberia" }
        else { Agregar $Area 'OK' "Descarga por lotes del legajo $IdLegajo rechazada ($(Resumen $r))" }
    }
}

# ---------------------------------------------------------------- API
function LoginApi([string]$Usuario, [string]$Clave) {
    $f = ArchivoTemporal ((@{ usuario = $Usuario; clave = $Clave } | ConvertTo-Json -Compress))
    $r = Http -Ruta 'api/v1/AuthController/login' -Metodo 'POST' -Datos @('-H', 'Content-Type: application/json', '--data-binary', "@$f")
    Remove-Item $f -Force -ErrorAction SilentlyContinue
    $j = Json $r
    if ($r.Code -eq 200 -and $j -and $j.data.access_token) { return @{ Ok = $true; Token = $j.data.access_token } }
    $msg = if ($j -and $j.message) { $j.message } else { Resumen $r }
    return @{ Ok = $false; Motivo = "HTTP $($r.Code): $msg" }
}
function Esperar([string]$Area, $r, [int[]]$Codigos, [string]$Que) {
    $j = Json $r
    $msg = if ($j -and $j.message) { " - " + $j.message } else { '' }
    if ($Codigos -contains $r.Code) { Agregar $Area 'OK' "$Que -> HTTP $($r.Code)$msg" }
    else { Agregar $Area 'FALLA' "$Que -> HTTP $($r.Code)$msg (esperado: $($Codigos -join '/'))" }
}
function CantidadApi($r, [string]$Campo = '') {
    $j = Json $r
    if (-not $j -or $null -eq $j.data) { return -1 }
    if ($Campo -ne '') { return @($j.data.$Campo).Count }
    return @($j.data).Count
}

# ================================================================= datos de prueba
if (-not (Get-Command curl.exe -ErrorAction SilentlyContinue)) { Write-Host "No se encontro curl.exe" -ForegroundColor Red; exit 1 }
Write-Host "SCANTEC - pruebas de la fase B" -ForegroundColor Cyan
Write-Host "URL: $BaseUrl"
if ($Prueba6) { Write-Host "Modo prueba 6: el rol 2 NO debe ver el legajo de prueba" -ForegroundColor Yellow }
Write-Host "Cerra la sesion de los usuarios de prueba en el navegador antes de seguir.`n" -ForegroundColor Yellow

$idExp     = [int](Pedir 'Id de un expediente del grupo del usuario rol 2' '21')
$idExpOtro = Pedir 'Id de un expediente de OTRO grupo (el rol 2 no debe verlo)'
$idLeg     = [int](Pedir 'Id de un legajo que el rol 2 puede ver' '30')

Write-Host "`nUsuarios WEB" -ForegroundColor Cyan
$wSuper = Pedir 'Usuario web superadmin (rol 1)'
$wAdmin = Pedir 'Usuario web administrador (rol 2)'
$wOper  = Pedir 'Usuario web operador (rol 3 o mayor)'
$wOperLegNo = ''; $wOperLegSi = ''; $wOperExpSi = ''; $wOperExpNo = ''
if ($wOper) {
    $wOperExpSi = Pedir '  Id de expediente que el operador SI debe ver'
    $wOperExpNo = Pedir '  Id de expediente que el operador NO debe ver'
    $wOperLegSi = Pedir '  Id de legajo que el operador SI debe ver'
    $wOperLegNo = Pedir '  Id de legajo que el operador NO debe ver'
}
Write-Host "`nCuentas API (fuente_registro = API)" -ForegroundColor Cyan
$aAdmin = Pedir 'Cuenta API con rol 2'
$aSinTipos = Pedir 'Cuenta API con un rol SIN tipos de legajo asignados'
$aSuper = Pedir 'Cuenta API con rol 1 (si existe)'

$claves = @{}
foreach ($u in @($wSuper, $wAdmin, $wOper, $aAdmin, $aSinTipos, $aSuper) | Where-Object { $_ } | Select-Object -Unique) {
    $claves[$u] = PedirClave $u
}
Write-Host ""

try {
    # ============================================================= WEB
    Write-Host "[1/2] Pruebas WEB" -ForegroundColor Yellow

    # Prueba 3: superadmin no ve contenido
    if ($wSuper) {
        $s = LoginWeb $wSuper $claves[$wSuper]
        if (-not $s.Ok) { Agregar 'Web superadmin' 'FALLA' "No pudo iniciar sesion: $($s.Motivo)" }
        else {
            Agregar 'Web superadmin' 'OK' "Inicio de sesion (destino: $($s.Destino))"
            foreach ($ruta in @('usuarios/listar', 'seguridad/roles', 'configuracion/listar')) {
                $r = Http -Ruta $ruta -Jar $s.Jar
                if ($r.Code -eq 200) { Agregar 'Web superadmin (P2)' 'OK' "Funcion de administracion '$ruta' disponible" }
                else { Agregar 'Web superadmin (P2)' 'AVISO' "'$ruta' -> $(Resumen $r)" }
            }
            ProbarExpedienteWeb 'Web superadmin (P3)' $s.Jar $idExp $false
            ProbarLegajoWeb     'Web superadmin (P3)' $s.Jar $idLeg $false
            ProbarPdfLegajoWeb  'Web superadmin (P3)' $s.Jar $idLeg $false
            ProbarLoteWeb       'Web superadmin (P3)' $s.Jar $idLeg $false
            LogoutWeb $s.Jar
        }
    } else { Agregar 'Web superadmin' 'OMITIDA' 'Sin usuario' }

    # Regresion rol 2 (y prueba 6 si corresponde)
    if ($wAdmin) {
        $s = LoginWeb $wAdmin $claves[$wAdmin]
        if (-not $s.Ok) { Agregar 'Web rol 2' 'FALLA' "No pudo iniciar sesion: $($s.Motivo)" }
        else {
            Agregar 'Web rol 2' 'OK' "Inicio de sesion (destino: $($s.Destino))"
            $area = if ($Prueba6) { 'Web rol 2 (P6)' } else { 'Web rol 2 (regresion)' }
            ProbarExpedienteWeb $area $s.Jar $idExp $true
            if ($idExpOtro) { ProbarExpedienteWeb $area $s.Jar ([int]$idExpOtro) $false }
            ProbarLegajoWeb    $area $s.Jar $idLeg (-not $Prueba6)
            ProbarPdfLegajoWeb $area $s.Jar $idLeg (-not $Prueba6)
            ProbarLoteWeb      $area $s.Jar $idLeg (-not $Prueba6)
            ProbarLoteWeb      'Web rol 2 (CSRF)' $s.Jar $idLeg $false -TokenFalso
            LogoutWeb $s.Jar
        }
    } else { Agregar 'Web rol 2' 'OMITIDA' 'Sin usuario' }

    # Prueba 4: operador ve solo lo suyo
    if ($wOper) {
        $s = LoginWeb $wOper $claves[$wOper]
        if (-not $s.Ok) { Agregar 'Web operador (P4)' 'FALLA' "No pudo iniciar sesion: $($s.Motivo)" }
        else {
            Agregar 'Web operador (P4)' 'OK' "Inicio de sesion (destino: $($s.Destino))"
            if ($wOperLegSi) { ProbarLegajoWeb 'Web operador (P4)' $s.Jar ([int]$wOperLegSi) $true }
            if ($wOperLegNo) { ProbarLegajoWeb 'Web operador (P4)' $s.Jar ([int]$wOperLegNo) $false }
            if ($wOperExpSi) { ProbarExpedienteWeb 'Web operador (P4)' $s.Jar ([int]$wOperExpSi) $true }
            if ($wOperExpNo) { ProbarExpedienteWeb 'Web operador (P4)' $s.Jar ([int]$wOperExpNo) $false }
            LogoutWeb $s.Jar
        }
    } else { Agregar 'Web operador (P4)' 'OMITIDA' 'Sin usuario' }

    # ============================================================= API
    Write-Host "[2/2] Pruebas API" -ForegroundColor Yellow

    Esperar 'API sin token' (Http -Ruta 'api/v1/ExpedientesController/listar') @(401) 'Expedientes/listar sin token'
    Esperar 'API sin token' (Http -Ruta 'api/v1/LegajosController/listar?termino=' -Token 'token.invalido.prueba') @(401) 'Legajos/listar con token invalido'

    if ($aAdmin) {
        $l = LoginApi $aAdmin $claves[$aAdmin]
        if (-not $l.Ok) { Agregar 'API rol 2' 'FALLA' "Login: $($l.Motivo)" }
        else {
            $t = $l.Token
            $r = Http -Ruta 'api/v1/ExpedientesController/listar' -Token $t
            $n = CantidadApi $r
            if ($r.Code -eq 200 -and $n -gt 0) { Agregar 'API rol 2' 'OK' "Expedientes/listar devuelve $n registro(s)" }
            elseif ($r.Code -eq 200) { Agregar 'API rol 2' 'AVISO' 'Expedientes/listar devuelve 0 registros (su grupo no tiene documentos?)' }
            else { Esperar 'API rol 2' $r @(200) 'Expedientes/listar' }

            $r = Http -Ruta "api/v1/ExpedientesController/verDocumento?id_expediente=$idExp" -Token $t
            if ($r.Tipo -match 'pdf') { Agregar 'API rol 2' 'OK' "Expedientes/verDocumento $idExp entrega el PDF" }
            else { Esperar 'API rol 2' $r @(200) "Expedientes/verDocumento $idExp" }
            if ($idExpOtro) { Esperar 'API rol 2' (Http -Ruta "api/v1/ExpedientesController/verDocumento?id_expediente=$idExpOtro" -Token $t) @(404) "Expedientes/verDocumento $idExpOtro (otro grupo)" }

            $area = if ($Prueba6) { 'API rol 2 (P6)' } else { 'API rol 2' }
            $r = Http -Ruta 'api/v1/LegajosController/listar_tipoLegajos' -Token $t
            Agregar $area $(if ($r.Code -eq 200) { 'OK' } else { 'FALLA' }) "Legajos/listar_tipoLegajos -> HTTP $($r.Code), $(CantidadApi $r 'tipos_legajo') tipo(s)"
            $r = Http -Ruta "api/v1/LegajosController/verDocumento?id_legajo=$idLeg" -Token $t
            if ($Prueba6) { Esperar $area $r @(403, 404) "Legajos/verDocumento $idLeg (tipo quitado)" }
            elseif ($r.Tipo -match 'pdf') { Agregar $area 'OK' "Legajos/verDocumento $idLeg entrega el PDF" }
            elseif ($r.Code -eq 404) { Agregar $area 'AVISO' "Legajos/verDocumento $idLeg -> 404 (puede no tener PDF final generado)" }
            else { Esperar $area $r @(200) "Legajos/verDocumento $idLeg" }
        }
    } else { Agregar 'API rol 2' 'OMITIDA' 'Sin cuenta' }

    # Prueba 5: rol sin tipos de legajo -> lista vacia y rechazo
    if ($aSinTipos) {
        $l = LoginApi $aSinTipos $claves[$aSinTipos]
        if (-not $l.Ok) { Agregar 'API sin tipos (P5)' 'FALLA' "Login: $($l.Motivo)" }
        else {
            $t = $l.Token
            $r = Http -Ruta 'api/v1/LegajosController/listar_tipoLegajos' -Token $t
            $n = CantidadApi $r 'tipos_legajo'
            Agregar 'API sin tipos (P5)' $(if ($r.Code -eq 200 -and $n -eq 0) { 'OK' } else { 'FALLA' }) "Legajos/listar_tipoLegajos -> HTTP $($r.Code), $n tipo(s) (esperado 0)"
            $r = Http -Ruta 'api/v1/LegajosController/listar?termino=' -Token $t
            $n = CantidadApi $r 'resultados'
            Agregar 'API sin tipos (P5)' $(if ($r.Code -eq 200 -and $n -eq 0) { 'OK' } else { 'FALLA' }) "Legajos/listar -> HTTP $($r.Code), $n resultado(s) (esperado 0)"
            Esperar 'API sin tipos (P5)' (Http -Ruta "api/v1/LegajosController/verDocumento?id_legajo=$idLeg" -Token $t) @(403, 404) "Legajos/verDocumento $idLeg"
        }
    } else { Agregar 'API sin tipos (P5)' 'OMITIDA' 'Sin cuenta' }

    # Superadmin por API: no ve contenido
    if ($aSuper) {
        $l = LoginApi $aSuper $claves[$aSuper]
        if (-not $l.Ok) { Agregar 'API superadmin' 'FALLA' "Login: $($l.Motivo)" }
        else {
            $t = $l.Token
            $r = Http -Ruta 'api/v1/ExpedientesController/listar' -Token $t
            $n = CantidadApi $r
            Agregar 'API superadmin' $(if ($r.Code -eq 200 -and $n -eq 0) { 'OK' } elseif ($r.Code -eq 403) { 'OK' } else { 'FALLA' }) "Expedientes/listar -> HTTP $($r.Code), $n registro(s) (esperado 0)"
            Esperar 'API superadmin' (Http -Ruta "api/v1/ExpedientesController/verDocumento?id_expediente=$idExp" -Token $t) @(404) "Expedientes/verDocumento $idExp"
            $r = Http -Ruta 'api/v1/LegajosController/listar?termino=' -Token $t
            $n = CantidadApi $r 'resultados'
            Agregar 'API superadmin' $(if ($n -le 0) { 'OK' } else { 'FALLA' }) "Legajos/listar -> HTTP $($r.Code), $n resultado(s) (esperado 0)"
            Esperar 'API superadmin' (Http -Ruta "api/v1/LegajosController/verDocumento?id_legajo=$idLeg" -Token $t) @(403, 404) "Legajos/verDocumento $idLeg"
            if ($ProbarEliminarApi) {
                Esperar 'API superadmin' (Http -Ruta "api/v1/ExpedientesController/eliminar/$idExp" -Metodo 'POST' -Token $t) @(404) "Expedientes/eliminar $idExp (no debe darlo de baja)"
            } else { Agregar 'API superadmin' 'OMITIDA' 'Expedientes/eliminar (usar -ProbarEliminarApi)' }
        }
    } else { Agregar 'API superadmin' 'OMITIDA' 'Sin cuenta' }
}
finally {
    $claves.Clear()
    Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
}

# ================================================================= reporte
$fallas = @($resultados | Where-Object Estado -eq 'FALLA').Count
$avisos = @($resultados | Where-Object Estado -eq 'AVISO').Count
$oks    = @($resultados | Where-Object Estado -eq 'OK').Count
$desde  = $inicio.ToString('yyyy-MM-dd HH:mm:ss')

$lineas = @()
$lineas += "SCANTEC - pruebas fase B - $(Get-Date -Format 'yyyy-MM-dd HH:mm')"
$lineas += "URL: $BaseUrl" + $(if ($Prueba6) { '  (modo prueba 6)' } else { '' })
$lineas += "Resultado: $oks OK, $fallas FALLAS, $avisos AVISOS"
$lineas += ""
foreach ($x in $resultados) { $lineas += ("[{0}] {1}: {2}" -f $x.Estado, $x.Area, $x.Detalle) }
$lineas += ""
$lineas += "Verificar en la base los rechazos registrados durante la prueba:"
$lineas += "SELECT usuario, motivo, timestamp FROM intentos_login_fallidos WHERE timestamp >= '$desde' ORDER BY timestamp;"

$carpeta = Join-Path $Raiz 'tools\reportes'
if (-not (Test-Path $carpeta)) { New-Item -ItemType Directory -Path $carpeta | Out-Null }
$archivo = Join-Path $carpeta ("fase_b_" + (Get-Date -Format 'yyyyMMdd_HHmm') + ".txt")
$lineas | Out-File -FilePath $archivo -Encoding UTF8
try { $lineas -join "`r`n" | Set-Clipboard } catch { }

Write-Host ""
$color = if ($fallas -gt 0) { 'Red' } elseif ($avisos -gt 0) { 'Yellow' } else { 'Green' }
Write-Host "Resultado: $oks OK, $fallas FALLAS, $avisos AVISOS" -ForegroundColor $color
Write-Host "Reporte: $archivo (copiado al portapapeles)"
Write-Host "Consulta para la base:" -ForegroundColor Cyan
Write-Host "SELECT usuario, motivo, timestamp FROM intentos_login_fallidos WHERE timestamp >= '$desde' ORDER BY timestamp;"