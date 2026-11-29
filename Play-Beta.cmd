@echo off
setlocal EnableExtensions
pushd "%~dp0.." || exit /b 1
set "mode=%~1"
if not defined mode set "mode=beta"
set "detile=0"
set "gap=0"
if /i "%mode%"=="base" goto ready
if /i "%mode%"=="copies" set "gap=256"
if /i "%mode%"=="copies" goto ready
if /i "%mode%"=="textures" set "detile=1"
if /i "%mode%"=="textures" goto ready
if /i not "%mode%"=="beta" goto usage
set "gap=256"
set "detile=1"
:ready
if not exist "victory.exe" goto missing
if not exist "game_scarlett_master.exe" goto missing
echo VIctory %mode% - GPU_DETILE=%detile% CARD_STEPS_JOIN=%gap%
if /i "%~2"=="check" goto ok
if not "%~2"=="" goto usage
"victory.exe" play "game_scarlett_master.exe" --series-s --set VICTORY_GPU_DETILE=%detile% --set VICTORY_CARD_STEPS_JOIN=%gap%
set "result=%errorlevel%"
popd
exit /b %result%
:usage
echo Usage: Play-Beta.cmd [beta^|base^|textures^|copies] [check]
popd
exit /b 2
:missing
echo Missing victory.exe or game_scarlett_master.exe in the game folder.
popd
exit /b 1
:ok
popd
exit /b 0
