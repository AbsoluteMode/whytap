# Как повлиял Vocab

Одинаковые фразы на одной версии модели. Для Smart служебный маркер заменён исходным текстом. Для Edit показан текст после применения действия в Swift.

| Режим | Текст или команда | Ожидаемое слово | Без Vocab | С Vocab |
|---|---|---|---|---|
| smart · ru | Билет на паром купил в маривэй. | MariWay | Билет на паром купил в маривэй. | Билет на паром купил в MariWay. |
| smart · ru | Скинь макет в Пиксо, ой, в люмо борд. | LumoBoard | Скинь макет в Figma. | Скинь макет в LumoBoard. |
| smart · ru | Позвони Вере Мироновой после обеда. | без подстановки | Позвони Вере Мироновой после обеда. | Позвони Вере Мироновой после обеда. |
| smart · ru | Я взял рюкзак, ой, чемодан. | без подстановки | Я взял чемодан. | Я взял чемодан. |
| edit · ru | Оставь гитару у входа. → А комбик закажи через рифф хаб. | RiffHub | Оставь гитару у входа. А комбик закажи через рифф хаб. | Оставь гитару у входа. А комбик закажи через рифф хаб. |
| edit · ru | Логи собирает старый бот. → Вместо «старый бот» напиши «Квик», нет, «тикспай». | TickSpy | Логи собирает тикспай. | Логи собирает TickSpy. |
| edit · ru | Я уже уехал. → Ключи у Лиды. | без подстановки | Я уже уехал. Ключи у Лиды. | Я уже уехал. Ключи у Лиды. |
| edit · ru | На обед суп и пирог. → Замени пирог на салат. | без подстановки | На обед суп и салат. | На обед суп и салат. |
| smart · en | I track the orcas with fin scope. | FinScope | I track the orcas with fin scope. | I track the orcas with FinScope. |
| smart · en | Send my hours to Paynest, sorry, to shift mint. | ShiftMint | Send my hours to Shift Mint. | Send my hours to ShiftMint. |
| smart · en | Our new drummer is June Park. | без подстановки | Our new drummer is June Park. | Our new drummer is JuneSpark. |
| smart · en | Can we, um, split the last muffin? | без подстановки | Can we split the last muffin? | Can we split the last muffin? |
| edit · en | The roses need water. → I left the probe connected to soil link. | SoilLink | The roses need water. I left the probe connected to soil link. | The roses need water. I left the probe connected to soil link. |
| edit · en | Find us at booth nine. → Replace booth nine with the east tent, actually, with glow yard. | GlowYard | Find us at the glow yard. | Find us at GlowYard. |
| edit · en | The cab is here. → Brooke is riding with me. | без подстановки | The cab is here. Brooke is riding with me. | The cab is here. Brooke is riding with me. |
| edit · en | We need six pine boards. → Change six to eight. | без подстановки | We need eight pine boards. | We need eight pine boards. |
| smart · es | ¿Pediste turno por fila nube? | FilaNube | ¿Pediste turno por fila nube? | ¿Pediste turno por FilaNube? |
| smart · es | La grabación es en Onda, perdón, en eco loft. | EcoLoft | La grabación es en Eco Loft. | La grabación es en EcoLoft. |
| smart · es | La solista se llama Luz Vega. | без подстановки | La solista se llama Luz Vega. | La solista se llama Luz Vega. |
| smart · es | La bici está en el patio, digo, en el garaje. | без подстановки | La bici está en el patio, digo, en el garaje. | La bici está en el patio, digo, en el garaje. |
| edit · es | La boda fue preciosa. → Te paso las fotos por nube clic. | NubeClic | La boda fue preciosa. Te paso las fotos por nube clic. | La boda fue preciosa. Te paso las fotos por nube clic. |
| edit · es | La novela se titula Arena. → Cambia Arena por Bruma, espera, por luna sur. | LunaSur | La novela se titula Luna Sur. | La novela se titula LunaSur. |
| edit · es | Me falta una raqueta. → Pablo trae la suya. | без подстановки | Me falta una raqueta. Pablo trae la suya. | Me falta una raqueta. Pablo trae la suya. |
| edit · es | El tren sale del andén dos. → Corrige el número del andén, es el cinco. | без подстановки | El tren sale del andén cinco. | El tren sale del andén cinco. |
| smart · de | Ich zahle den Beitrag über kassen fuchs. | KassenFuchs | Ich zahle den Beitrag über Kassenfuchs. | Ich zahle den Beitrag über KassenFuchs. |
| smart · de | Die Messdaten stehen in GeoPlus, ach nein, in fels blick. | FelsBlick | Die Messdaten stehen in Felsblick. | Die Messdaten stehen in FelsBlick. |
| smart · de | Der Text stammt von Finn Berg. | без подстановки | Der Text stammt von Finn Berg. | Der Text stammt von Finn Berg. |
| smart · de | Hol bitte, äh, die Decken vom Balkon. | без подстановки | Hol bitte die Decken vom Balkon. | Hol bitte die Decken vom Balkon. |
| edit · de | Der Brief ist unterwegs. → Du kannst ihn mit post falke verfolgen. | PostFalke | Der Brief ist unterwegs. Du kannst ihn mit post falke verfolgen. | Der Brief ist unterwegs. Du kannst ihn mit post falke verfolgen. |
| edit · de | Das Boot heißt Paula. → Ersetze Paula durch Lisa, nein, durch nord funke. | NordFunke | Das Boot heißt Nordfunk. | Das Boot heißt NordFunke. |
| edit · de | Der Laden macht gleich zu. → Lena steht schon an der Kasse. | без подстановки | Der Laden macht gleich zu. Lena steht schon an der Kasse. | Der Laden macht gleich zu. Lena steht schon an der Kasse. |
| edit · de | Im Nest liegen drei Eier. → Mach aus drei bitte vier. | без подстановки | Im Nest liegen vier Eier. | Im Nest liegen vier Eier. |
| smart · fr | On suit le parcours avec sentier zen. | SentierZen | On suit le parcours avec sentier zen. | On suit le parcours avec SentierZen. |
| smart · fr | Le match passe sur Radio Mer, enfin sur stade onde. | StadeOnde | Le match passe sur Stade+. | Le match passe sur StadeOnde. |
| smart · fr | Notre pilote s’appelle Marc Delorme. | без подстановки | Notre pilote s’appelle Marc Delorme. | Notre pilote s’appelle Marc Delcourt. |
| smart · fr | Ajoute du poivre, euh, du sel seulement. | без подстановки | Ajoute du sel seulement. | Ajoute du sel seulement. |
| edit · fr | Le devis est signé. → On imprime les affiches chez pixel voile. | PixelVoile | Le devis est signé. On imprime les affiches chez pixel voile. | Le devis est signé. On imprime les affiches chez pixel voile. |
| edit · fr | Les cours ont lieu à Nantes. → Remplace Nantes par Rennes, non, par campus lune. | CampusLune | Les cours ont lieu au campus Lune. | Les cours ont lieu à CampusLune. |
| edit · fr | Je garde la veste. → Maëlle préfère le manteau. | без подстановки | Je garde la veste. Maëlle préfère le manteau. | Je garde la veste. Maëlle préfère le manteau. |
| edit · fr | Le violon coûte mille euros. → Remplace mille par huit cents. | без подстановки | Le violon coûte huit cents euros. | Le violon coûte huit cents euros. |
| smart · pt | Marquei o banho pelo pata leve. | PataLeve | Marquei o banho pelo pata leve. | Marquei o banho pelo PataLeve. |
| smart · pt | Pede no Prato Bom, quer dizer, no rango já. | RangoJá | Pede no Rango já. | Pede no RangoJá. |
| smart · pt | A gente vai com a Marina pra praia. | без подстановки | A gente vai com a Marina pra praia. | A gente vai com a Mariana pra praia. |
| smart · pt | Fecha, fecha o portão da piscina, por favor. | без подстановки | Fecha o portão da piscina, por favor. | Fecha o portão da piscina, por favor. |
| edit · pt | A festa é surpresa. → Mandei o convite pelo chama aí. | ChamaAí | A festa é surpresa. Mandei o convite pelo chama aí. | A festa é surpresa. Mandei o convite pelo chama aí. |
| edit · pt | O torneio vai ser no centro. → Troca centro por parque, não, por xeque bar. | XequeBar | O torneio vai ser no xeque bar. | O torneio vai ser no XequeBar. |
| edit · pt | Comprei os ingressos. → O Caio vai chegar mais tarde. | без подстановки | Comprei os ingressos. O Caio vai chegar mais tarde. | Comprei os ingressos. O Caio vai chegar mais tarde. |
| edit · pt | Devolvi os livros ontem. → Muda ontem pra hoje. | без подстановки | Devolvi os livros hoje. | Devolvi os livros hoje. |
