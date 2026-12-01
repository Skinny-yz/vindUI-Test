# Temas completos

Os presets Dark, Light, Midnight, Forest, Ocean, Sakura, Amethyst, Amber, Nord e Mint incluem as cores de controles, bordas e estados. As mudancas sao aplicadas aos elementos abertos e aos criados depois, sem mudar os valores dos controles.

As dez paletas têm identidades próprias: Dark usa grafite e lilás; Light usa tons de papel e azul; Midnight usa azul-noite; Forest e Mint usam verdes suaves; Ocean usa azul-petróleo; Sakura usa rosa ameixa; Amethyst usa violeta; Amber usa tons quentes; e Nord usa azul acinzentado. Superfícies, bordas e cores de estado acompanham cada preset.

Ao trocar de aba, o destaque colorido desliza junto com a barrinha lateral; o conteúdo também entra com uma transição curta. O cartão do perfil no rodapé é compacto e acompanha o tema.

```lua
VindUI:SetTheme("Midnight")
```

No exemplo, altere CONFIG.Theme. O tema e aplicado antes da intro.

Na aba Appearance, escolha tambem a familia de fonte: Figtree, Inter (quando disponível no cliente), Gotham, Roboto, Nunito, Source Sans, Ubuntu, Roboto Condensed, Builder Sans, Merriweather, Arial ou Code. A troca atualiza os textos que ja estao na tela e os elementos criados depois. A lista omite familias que o cliente não consegue carregar.

Cobertura: janela, navegacao, cards, toggles ligados/desligados, knobs, sliders, campos, placeholders, menus, bordas, dialogos, notificacoes, console, changelog, intro e superficies/textos dos paineis de integracao. As cores da marca Spotify, medalhas, avatares e os valores escolhidos no color picker continuam representando seus conteudos. Cores explicitamente fornecidas em opcoes como Intro.TextColor e GradientCard.ColorA/ColorB sao preservadas.

Cada preset redefine tambem ToggleOn, ToggleOff, ToggleKnob, ToggleKnobOn, SliderFill, SliderKnob, Card, Border, OnAccent, Info, Success, Warning e Danger. O Light usa cores de status mais escuras para contraste.

```lua
VindUI:SetTheme({Accent = Color3.fromRGB(150, 120, 255)})
-- Uma cor base atualiza as cores derivadas dos controles.
VindUI:SetTheme({ToggleOn = Color3.fromRGB(90, 180, 255)})
-- Uma cor especifica pode ser personalizada separadamente.
```

Ao fornecer cores base (Background, Surface, Text, TextDim, Accent), a paleta derivada e recalculada. Overrides passados na mesma tabela prevalecem. Escolher um preset restaura a paleta inteira.

Na aba Appearance, ajuste as cores e use **Custom theme name** + **Save current theme** para guardar sua paleta. O tema salvo aparece no seletor e fica em `NullUI/Assets/themes.json` quando o executor permite gravar arquivos. Para abrir a interface já com ele, salve uma vez, depois mude `CONFIG.Theme` no começo do example para o mesmo nome (por exemplo `Theme = "My Green"`) e execute o script. Os temas locais são lidos quando a biblioteca inicia, antes de `SetTheme` e da criação da janela. Também dá para salvar e trocar temas pelo código:

```lua
VindUI:SetTheme({Accent = Color3.fromRGB(90, 190, 150)})
VindUI:SaveTheme("My Green")
VindUI:SetTheme("My Green")
```

Use `Window:SetBackgroundFromUrl("https://site/image.png")` para carregar um link direto HTTPS de PNG/JPG, como um endereço `i.pinimg.com/...jpg`. Para URLs externas, o executor precisa oferecer `getcustomasset` ou `getsynasset`, `writefile` e uma função HTTP (`request`/`http_request` ou `game:HttpGet`). O host ainda pode bloquear downloads feitos por executores; se isso acontecer, use um Roblox image asset ID. Links comuns da web precisam ser baixados como asset local pelo executor.

Instalacao: substitua core.luau, full.luau, integrations.luau e example.luau. Atualize tambem modules, package.json, build.mjs e os testes para manter os fontes sincronizados. Mescle as pastas, mantendo seus outros arquivos.

Validacao: npm run test:ui passa para compilacao, temas em core/full, notificacoes existentes, construcao de paineis, estados de toggles, customizacao, intro, callbacks e escala. O antigo smoke test tem uma falha preexistente, reproduzida na versao original. Nao houve validacao visual desta revisao dentro do Roblox.

As alteracoes foram preparadas localmente e nao publicadas no GitHub.
