fx_version 'cerulean'
game 'gta5'
lua54 'yes'

author 'VOID — autoral e independente'
description 'VOID CHOP SHOP v2.0.0 — desmanche de veículos terrestres (Standalone, multi-framework)'
version '2.4.27'

shared_scripts {
  'config.lua',
  'config_motores.lua',
  'bridge/framework.lua',
}

client_scripts {
  'client/main.lua',
  'client/steps.lua',
  'client/phases.lua',
}

server_scripts {
  'server/persistence.lua',
  'server/antidupe.lua',
  'server/main.lua',
  'server/steps.lua',
  'server/phases.lua',
}

ui_page 'html/admin/index.html'

files {
  'config_catalogo.lua',
  'html/admin/index.html',
  'html/admin/style.css',
  'html/admin/app.js',
  'html/minigame/wheel.html',
  'html/minigame/cut.html',
  'html/minigame/engine.html',
  'html/minigame/icons.html',
  'html/minigame/bench.html',
  'html/minigame/img/wheel.png',
  'html/minigame/img/*.png',
  'html/minigame/img/*.svg',
}
