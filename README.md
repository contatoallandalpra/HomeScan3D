# HomeScan3D

App pessoal para escanear a casa em 3D com o LiDAR do iPhone (RoomPlan, iOS 17+).
Compila no GitHub Actions e instala pelo Windows com o Sideloadly. Não precisa de Mac.

## Novidades da versão 1.5

- Na aba **Medir em AR**, puxe as bolinhas laranja do móvel selecionado para mudar largura, profundidade e altura. O lado oposto fica parado, e o lado puxado encosta na parede ou no móvel vizinho.
- Giro com régua, 90° e Alinhar; medidas do móvel antes de colocar; caixa que vira mesa ou armário.

## Novidades da versão 1.4

- Aba **Medir em AR**: trena, caixas com altura, paredes marcadas no chão e móveis translúcidos em tamanho real, com medidas e a distância livre até a parede ou o móvel mais próximo.
- Abra um projeto nessa aba (ou toque no botão de AR do projeto) e marque os dois cantos de uma parede, em qualquer altura, para encaixar a planta no cômodo. O que mudar no AR aparece na planta e no 3D, e vice-versa.
- As medidas em AR são aproximadas. Confira com trena antes de comprar algo justo.

## Novidades da versão 1.3

- As linhas brancas aparecem mais rápido: a malha é montada em segundo plano, as áreas novas têm prioridade e a câmera roda a 60 quadros por segundo.
- No começo de cada cômodo, o app orienta a mover o iPhone para cima e para baixo até o LiDAR começar a ler.

## Novidades da versão 1.2

- Durante o scan, linhas brancas finas mostram o que o LiDAR já leu, inclusive nas paredes. Linhas grossas marcam paredes, portas, janelas e móveis reconhecidos pelo RoomPlan.
- A imagem começa azul e volta à cor natural conforme é escaneada. O azul é uma aproximação: vidros, espelhos e superfícies fora de alcance podem continuar azuis.
- A malha é ligada depois que o RoomPlan inicia, porque ele troca a configuração da ARSession. Se ela não ligar em 8 segundos, o app avisa e o scan continua.

## Novidades da versão 1.1

- Ao concluir, confira o cômodo em 3D ou na planta antes de salvar. Refazer e Próximo cômodo zeram a malha de cobertura e mantêm as coordenadas da sessão.
- A biblioteca tem busca, miniaturas baseadas nas paredes e confirmação de exclusão. As medidas e os objetos ficam em Detalhes. Toque no ícone de mira para recentralizar o modelo ou use a tela cheia.

## O que o app faz

- Escaneia um cômodo por vez e salva (Documents/rooms.json).
- Junta os cômodos da mesma sessão numa casa só (StructureBuilder).
- Mostra a **planta baixa 2D com medidas**: comprimento de cada parede, área do piso, perímetro,
  pé-direito e dimensões do cômodo (ou da casa montada).
- Exporta a planta em PDF e PNG.
- Mostra o modelo em 3D e em AR pelo Quick Look, que já tem o botão de compartilhar.
- Exporta USDZ, OBJ e a planta para Arquivos › No meu iPhone › HomeScan3D › Exports.
- Tela de resultado escura com **3D interativo** (girar, zoom, tela cheia), **planta com símbolos**
  (portas com arco, janelas, móveis), **edição da planta** (mover, girar e remover móveis),
  contagem de paredes/portas/janelas/objetos, objetos detectados, renomear, AR em tamanho real e compartilhar.
- **Apartamento de exemplo** embutido para ver tudo sem escanear.
- **Desenhar planta do zero** (em branco ou retângulo com medidas) e **editar paredes** de qualquer planta:
  arrastar cantos e paredes (com ímã e grade de 5 cm), digitar comprimento e pé-direito, adicionar e
  arrastar portas, janelas e vãos, apagar e desenhar paredes. Os cômodos e as áreas são recalculados sozinhos.

## 1. Compilar no GitHub

1. Crie um repositório **público** no GitHub. Em repositório público o build é gratuito.
2. Suba todos os arquivos, incluindo a pasta `.github`:
   ```
   git init && git add . && git commit -m "HomeScan3D v1"
   git branch -M main
   git remote add origin https://github.com/SEU_USUARIO/HomeScan3D.git
   git push -u origin main
   ```
3. Na aba **Actions**, o workflow "Build IPA" roda sozinho a cada push (leva uns 5 a 10 minutos).
4. Quando terminar, abra o build e baixe o artefato **HomeScan3D-ipa**. Ele vem em zip; extraia o `HomeScan3D.ipa`.

### Teste manual no iPhone com LiDAR

1. Abra o scanner: a imagem deve começar azul. Aponte para uma parede: ela deve recuperar a cor natural, com linhas brancas finas. Quinas, portas, janelas e móveis devem ganhar linhas grossas.
2. Teste Concluir com poucos dados, aviso de erro, nova tentativa e cancelamento de saída. Confira a revisão 3D e a planta. Refaça a captura e verifique se a cobertura anterior foi limpa.
3. Salve, atravesse uma porta, escaneie outro cômodo e use Montar casa. Confira o alinhamento da passagem. Encerre e verifique que a câmera foi desligada.
4. Reabra projetos antigos, pesquise por nome, edite uma parede e verifique a miniatura ao voltar. Teste tela cheia, Detalhes, exportação e o cancelamento da exclusão.

## 2. Instalar no iPhone (Windows)

1. Instale o **iTunes** e o **iCloud** pelo site da Apple (não pela Microsoft Store).
2. Instale o **Sideloadly** (sideloadly.io).
3. Conecte o iPhone pelo cabo e toque em "Confiar" no celular.
4. Arraste o `.ipa` para o Sideloadly, digite seu Apple ID e clique em **Start**.
5. No iPhone:
   - Ajustes › Privacidade e Segurança › **Modo de Desenvolvedor** › ativar (o iPhone reinicia).
   - Ajustes › Geral › VPN e Gerenciamento de Dispositivos › confie no seu Apple ID.

Com Apple ID gratuito, o app expira em 7 dias. Para renovar, reinstale pelo Sideloadly **por cima**,
sem apagar o app, e os scans continuam lá.

## 3. Como escanear bem

- **Escaneie a casa inteira sem sair do scanner.** Só os cômodos da mesma sessão podem ser juntados.
  Ao tocar em **Sair** ou **Terminar**, a câmera e o LiDAR são desligados e a sessão acaba.
- Em cada cômodo, toque em **Concluir**, espere o processamento (aparecem área e dimensões),
  depois em **Salvar cômodo**. Em seguida, **Próximo cômodo** ou **Terminar**.
- Passe de um cômodo para o outro **andando pela porta**, com o celular apontado à frente.
  Isso mantém o rastreamento entre os cômodos.
- Ande devagar, com boa iluminação, e passe a câmera por todas as paredes, pelo chão perto dos móveis, pelas portas e janelas.
- Toque num cômodo para ver a planta com as medidas, o 3D/AR e as exportações.
- Com 2 ou mais cômodos na sessão, aparece **Montar casa**, que mostra a planta da casa inteira.
- Arraste o cômodo para a esquerda (ou segure o dedo) para apagar.

## Estrutura

```
project.yml                     XcodeGen (gera o .xcodeproj no build)
.github/workflows/build.yml     build na nuvem + empacota o .ipa
Sources/
  App/HomeScan3DApp.swift
  Models/ScannedRoom.swift      cômodo salvo + agrupamento por sessão
  Storage/ProjectStore.swift    persistência em JSON
  Scan/ScanSession.swift        ARSession compartilhada entre cômodos
  Scan/RoomCaptureContainer.swift  RoomCaptureView dentro do SwiftUI
  AR/ARMeasureScreen.swift      aba Medir em AR: ferramentas, projeto e folhas de edição
  AR/ARMeasureController.swift  sessão AR, mira, medições, gestos e encaixe da planta
  AR/ARNodes.swift              linhas, etiquetas e móveis translúcidos
  AR/PlanAlignment.swift        planta para o mundo real e distâncias livres
  Merge/HouseBuilder.swift      StructureBuilder
  Views/HomeView.swift          lista, montar casa, preview
  Views/ScanScreen.swift        tela de captura
  Views/ScanResultView.swift    resultado do scan: 3D, planta, estatísticas, AR e exportações
  Views/InteractivePlanView.swift  planta com zoom, pan e edição dos móveis
  Views/ResultComponents.swift  estatísticas, objetos detectados, medidas, compartilhar
  Models/ScanGeometry.swift     geometria do scan (RoomPlan ou exemplo)
  Models/SampleApartment.swift  apartamento de exemplo embutido
  Models/PlanEdits.swift        ajustes manuais dos móveis
  Models/DrawnPlan.swift        planta editável (paredes, portas, janelas, móveis) e detecção de cômodos
  Scene3D/DollhouseBuilder.swift  modelo 3D "casa de bonecas" (SceneKit)
  Scene3D/DollhouseView.swift   visualização 3D interativa
  Plan/FloorPlan.swift          geometria da planta e cálculo das medidas
  Plan/FloorPlanView.swift      desenho da planta (portas com arco, janelas, cotas)
  Plan/FurnitureSymbol.swift    símbolos de móveis em planta
  Plan/PlanCatalog.swift        nomes e ícones das categorias de móveis
  Export/Exporter.swift         USDZ, OBJ e planta em PDF/PNG
```

## Ideias para a v2

- Salvar o ARWorldMap para continuar um scan depois de fechar o app.
- Trocar as caixas dos móveis por modelos 3D (`CapturedRoom.ModelProvider`).
