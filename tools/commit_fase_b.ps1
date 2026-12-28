<#
  SCANTEC - Commit de la fase B
  ------------------------------------------------------------
  Uso (desde la raiz del proyecto):
    powershell -ExecutionPolicy Bypass -File .\tools\commit_fase_b.ps1

  Que hace:
    1. Agrega tools/reportes/ al .gitignore (los reportes de prueba no van al repositorio)
    2. Revisa la sintaxis (php -l) de los PHP modificados o nuevos
    3. Prepara solo archivos ya versionados + el script de pruebas (no agrega archivos sueltos)
    4. Frena si entre lo preparado hay archivos sensibles (.env, .lic, .sql, logs, reportes)
    5. Muestra la lista, pide confirmacion, hace el commit y pregunta si se sube
#>
param(
    [string]$Php = "C:\xampp\php-8.2.35\php.exe"
)

$Raiz = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
Set-Location $Raiz
Write-Host "SCANTEC - commit de la fase B" -ForegroundColor Cyan
Write-Host "Proyecto: $Raiz"

if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Write-Host "No se encontro git" -ForegroundColor Red; exit 1 }
$rama = (git rev-parse --abbrev-ref HEAD).Trim()
Write-Host "Rama: $rama`n"

# 1. .gitignore
$gi = Join-Path $Raiz '.gitignore'
$contenido = if (Test-Path $gi) { Get-Content $gi } else { @() }
if (-not ($contenido -match '^\s*/?tools/reportes/?\s*$')) {
    Add-Content -Path $gi -Value "`r`n# Reportes de pruebas locales`r`ntools/reportes/"
    Write-Host "[OK] tools/reportes/ agregado al .gitignore" -ForegroundColor Green
} else {
    Write-Host "[OK] .gitignore ya excluye tools/reportes/" -ForegroundColor Green
}

# 2. Sintaxis de los PHP modificados o nuevos
$cambiados = @(@(git diff --name-only HEAD) + @(git ls-files --others --exclude-standard) |
    Where-Object { $_ -like '*.php' } | Select-Object -Unique)
$erroresSintaxis = 0
if ($cambiados.Count -gt 0) {
    if (-not (Test-Path $Php)) { Write-Host "[AVISO] No se encontro PHP en ${Php}: se omite php -l" -ForegroundColor Yellow }
    else {
        foreach ($f in $cambiados) {
            if (-not (Test-Path $f)) { continue }
            $salida = (& $Php -l $f 2>&1 | Out-String)
            if ($salida -notmatch 'No syntax errors') { $erroresSintaxis++; Write-Host "[FALLA] $f -> $($salida.Trim())" -ForegroundColor Red }
        }
        if ($erroresSintaxis -eq 0) { Write-Host "[OK] Sintaxis correcta en $($cambiados.Count) archivo(s) PHP modificados" -ForegroundColor Green }
    }
}
if ($erroresSintaxis -gt 0) { Write-Host "`nCorregir los errores de sintaxis antes del commit." -ForegroundColor Red; exit 1 }

# 3. Preparar: modificaciones de archivos ya versionados + archivos nuevos de esta fase
git add -u
if (Test-Path '.gitignore') { git add -- .gitignore }
# tools/ esta en el .gitignore: estos dos scripts se agregan a proposito (no tienen secretos)
foreach ($nuevo in @('tools/prueba_fase_b.ps1', 'tools/commit_fase_b.ps1')) {
    if (Test-Path $nuevo) { git add -f -- $nuevo }
}

# 4. Control de archivos sensibles entre lo preparado
#    Se ignoran las BAJAS (--diff-filter=d): sacar un .lic del repositorio con git rm --cached es correcto
$preparados = @(git diff --cached --name-only)
$agregadosOModificados = @(git diff --cached --name-only --diff-filter=d)
$sensibles = @($agregadosOModificados | Where-Object { $_ -match '(^|/)\.env|\.lic$|\.sql$|\.log$|\.bak$|^tools/reportes/|phpinfo\.php$' })
if ($sensibles.Count -gt 0) {
    Write-Host "`n[FALLA] Hay archivos sensibles preparados para el commit:" -ForegroundColor Red
    $sensibles | ForEach-Object { Write-Host "   $_" -ForegroundColor Red }
    Write-Host "Sacalos con: git restore --staged <archivo>   y volve a correr el script." -ForegroundColor Yellow
    exit 1
}
if ($preparados.Count -eq 0) { Write-Host "`nNo hay cambios para confirmar." -ForegroundColor Yellow; exit 0 }

Write-Host "`nArchivos que entran en el commit ($($preparados.Count)):" -ForegroundColor Cyan
git diff --cached --stat
$sueltos = @(git ls-files --others --exclude-standard)
if ($sueltos.Count -gt 0) {
    Write-Host "`nArchivos nuevos que NO se agregaron (revisar si alguno debe ir):" -ForegroundColor Yellow
    $sueltos | Select-Object -First 30 | ForEach-Object { Write-Host "   $_" }
    if ($sueltos.Count -gt 30) { Write-Host "   ... y $($sueltos.Count - 30) mas" }
}

# 5. Commit
$mensaje = @"
Fase B: el rol 1 administra pero no ve contenido

- Se quitan las excepciones del rol 1 en Legajos (web y API), Expedientes (web y API) y Dashboard
- El acceso a contenido depende solo del grupo (Expedientes) y de los tipos de legajo del rol (Legajos)
- Rechazos con mensaje generico (404 en la API) y registro en auditoria: expedientes, legajos, PDF y lotes
- registrarAccesoDenegado() pasa a la clase base Controllers
- procesar_lote_legajos: hash_equals para el token y registro de legajos sin acceso
- API Expedientes: eliminar y editar validan el grupo; verDocumento con returns explicitos
- API Legajos: verDocumento y verDocumentoIndividual sin excepciones por rol
- Migracion: el rol 2 recibe todos los tipos de legajo explicitos; se borran los tipos del rol 1
- tools/prueba_fase_b.ps1: pruebas automaticas web y API (validadas 28/12/2026)
"@
Write-Host ""
$ok = Read-Host "Confirmar el commit con estos archivos? (S/N)"
if ($ok -notmatch '^[sS]') { Write-Host "Cancelado. Los archivos quedan preparados (git restore --staged . para deshacer)."; exit 0 }

$tmp = Join-Path $env:TEMP ("scantec_commit_" + [guid]::NewGuid().ToString('N') + ".txt")
[IO.File]::WriteAllText($tmp, $mensaje, (New-Object Text.UTF8Encoding($false)))
git commit -F $tmp
$codigo = $LASTEXITCODE
Remove-Item $tmp -Force -ErrorAction SilentlyContinue
if ($codigo -ne 0) { Write-Host "El commit fallo (revisar el mensaje del hook pre-commit)." -ForegroundColor Red; exit 1 }

Write-Host "`n[OK] Commit creado:" -ForegroundColor Green
git log -1 --oneline

$subir = Read-Host "`nSubir a origin/$rama ahora? (S/N)"
if ($subir -match '^[sS]') {
    git push origin $rama
    if ($LASTEXITCODE -eq 0) { Write-Host "[OK] Subido a origin/$rama" -ForegroundColor Green }
    else { Write-Host "El push fallo: revisar la conexion o las credenciales." -ForegroundColor Red }
}