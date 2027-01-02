'use strict';

    const $ = (selector, root = document) => root.querySelector(selector);
    const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];
    const icon = (name, cls = '') => `<svg class="icon ${cls}" aria-hidden="true"><use href="#i-${name}"/></svg>`;
    const escapeHTML = value => String(value).replace(/[&<>"']/g, character => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[character]));
    const storageKey = 'modu-discovery-offline-v1';
    const books = [
      { id:1, title:'雾港来信', author:'林屿', art:'art/01.svg', genre:'治愈悬疑', progress:36, chapter:11, intro:'在一座常年起雾的海港，修复旧信的年轻人收到了一封写给未来的信。信里只有一句话：如果灯塔再次亮起，请替我去见一个人。关于离别、重逢，以及那些终会抵达的心意。' },
      { id:2, title:'长安夜行录', author:'陆行舟', art:'art/02.svg', genre:'古风奇谭', progress:18, chapter:5, intro:'长安的白日属于行人，夜晚属于故事。一个守着旧灯铺的少女，一位不会写自己名字的夜行客，循着失传的灯谱走入坊巷深处。月下有未解的谜，也有愿为彼此照亮归途的人。' },
      { id:3, title:'山海之间', author:'沈岚', art:'art/03.svg', genre:'山野散文', progress:62, chapter:19, intro:'离开熟悉的城市，沿着溪流、山脊与海岸缓慢行走。这里没有必须赶到的终点，只有一间山中茶铺、几位偶然相逢的人，和重新听见自己心声的时刻。' },
      { id:4, title:'远星回响', author:'纪川', art:'art/04.svg', genre:'科幻远行', progress:0, chapter:0, intro:'沉默了四十年的远航探测器，忽然送回一段地球上不存在的海浪声。年轻的声音档案员启程追寻这道回响，直到她发现，宇宙也许一直记得我们遗忘的事。' },
      { id:5, title:'春日来迟', author:'温禾', art:'art/05.svg', genre:'温暖日常', progress:100, chapter:31, intro:'故乡的花店在一个格外寒冷的春天重新开门。迟到的花、未说完的话，以及几个不再急着赶路的人，在这条小街上慢慢等来各自的晴天。' },
      { id:6, title:'雪线以北', author:'顾远', art:'art/06.svg', genre:'自然纪行', progress:0, chapter:0, intro:'一位气象观测员在雪线以北的山站度过漫长冬季。他记录风向、积雪和候鸟，也记录一个人与广阔天地相处时，如何重新理解孤独与陪伴。' },
      { id:7, title:'旧巷书店', author:'许知南', art:'art/07.svg', genre:'城市故事', progress:0, chapter:0, intro:'旧巷尽头有一家没有招牌的书店。店主相信，每一本旧书都在等一个合适的读者。当拆迁通知贴上巷口，一群素不相识的人开始为书店写下最后一本书。' },
      { id:8, title:'潮汐档案', author:'许青川', art:'art/08.svg', genre:'海港悬疑', progress:0, chapter:0, complete:false, intro:'即将撤并的潮位站里，许照发现了一份多记录了十三分钟的旧潮汐表。被涂去的时间指向一艘没有出港记录的渡船，也指向母亲从未提起的那个雨夜。她和一名退休的测量员沿着堤岸，替城市找回一段被水声盖住的记忆。' },
      { id:9, title:'松下问剑', author:'谢知微', art:'art/09.svg', genre:'江湖行旅', progress:0, chapter:0, complete:true, intro:'沈微带着一柄未开刃的剑，去山中向最后一位铸剑人问路。老人却请她修桥、送茶，陪一名不愿离家的少年走过山口。等到她终于能说出自己为何拔剑，剑已不必出鞘。' },
      { id:10, title:'失重花园', author:'周遥', art:'art/10.svg', genre:'近未来', progress:0, chapter:0, complete:false, intro:'轨道温室停转的那一天，园艺师周宁接到最后一项任务：让一株从地球带来的槐树熬过没有重力的七十二小时。她借来旧衣、细绳和一只空水杯，在即将废弃的空间站里，为一场尚未发生的春天搭起临时的花园。' },
      { id:11, title:'槐里茶铺', author:'林小满', art:'art/11.svg', genre:'温暖日常', progress:0, chapter:0, complete:true, intro:'槐树下的老茶铺只剩最后一个夏天。林照替祖母守店，在一本赊账簿里读到街坊们没有说出口的心愿。一壶茶的工夫，足够让赶路的人歇脚，也足够让她决定，怎样留下这条街的味道。' },
      { id:12, title:'雨停在岛上', author:'陈汀', genre:'海岛散文', coverBg:'#839887', coverInk:'#f5f0dc', progress:0, chapter:0, complete:true, intro:'在离岸四十分钟的小岛住三天。看修伞人晾开一屋子旧伞，听渡船等雨，看一只猫在潮水退后走上堤岸。这些不赶时间的片刻，慢慢把一个疲惫的旅人送回生活。' },
      { id:13, title:'灯下过客', author:'孟西', genre:'古城异闻', coverBg:'#805744', coverInk:'#f4e8cc', progress:0, chapter:0, complete:true, intro:'城门关闭之后，一位送药人敲开废驿站的门。守夜老人借给他一盏不会被雨吹灭的灯，约定天亮前归还。灯照出的旧路上，每一个过客都在等一句迟到的告别。' },
      { id:14, title:'给明天的树', author:'苏北辰', genre:'科幻短篇', coverBg:'#4a6172', coverInk:'#e4e8d7', progress:0, chapter:0, complete:false, intro:'城市把一棵树的生长分给了三代人照看。退休的钟表匠收到一段来自未来的影像：他尚未出生的外孙，站在树荫下向他挥手。他决定在每一个平常的早晨，认真为明天浇一点水。' }
    ];
    const imagePreviewBook = {
      id:15, title:'山野图记', author:'', latest:'', intro:'', genre:'图像短篇',
      coverBg:'#839887', coverInk:'#f5f0dc', progress:0, chapter:0, complete:true,
      imagePage:'art/03.svg', chapterUrl:'https://slow.modu.example/volume/1'
    };
    books.push(imagePreviewBook);
    const extraStories = {
      8:[
        {title:'多出来的十三分钟',paragraphs:['潮位站的钥匙比许照想象中沉。她把它插进锁孔，转了两次，门轴才发出一声缓慢的低响。海风推着门缝钻进去，将桌上一张没有压住的表格翻到背面。','这里下个月就要撤并。市里的新仪器能把整片海湾的数据送到同一块屏幕上，再也不需要有人半夜穿过防波堤来读刻度。许照受托整理纸质记录，本来只打算停留一个下午。','她在一九八六年的文件夹里发现了那张表。每一格时间都端端正正，只有十月十七日夜里，多出一栏零点十三分。潮位低得异常，旁边写着两个小字：等船。那不是观测员该写的备注。','许照把纸移向窗边。墨迹下还有一道被刮去的铅笔线，像有人曾经划掉一个名字，却舍不得把纸撕掉。她想起母亲常说，海边的夜晚不能只看钟，还要看水往哪里走。','走廊里传来脚步。一个穿旧工作服的老人停在门口，手里提着保温壶。他没有问她是谁，只看了一眼桌面，低声说：“那一页，你先别装箱。”']},
        {title:'堤岸上的刻痕',paragraphs:['老人姓梁，曾在这里做了三十二年观测员。他带许照沿堤岸往南走，经过一段新修的护栏，忽然蹲下来，用掌心擦掉石缝里的青苔。','石头上有三道刻痕。最高的一道属于台风，最低的一道是常年潮位，中间那道很短，尾端还留下一个几乎磨平的圆点。老梁说，那晚的水就退到这里，露出了平时看不见的旧石阶。','“渡船不是没开出去，”他说，“是有人不愿意让那次出港只剩一行数字。”许照没有接话。她第一次意识到，母亲年轻时待过的海湾，并不是自己熟悉的那片风景。','回到站里，她找出旧航道图。石阶通向一座已经拆掉的临时码头，那里原来有一间夜校。图纸边上，夹着一张被折了四次的课程表。']},
        {title:'仍然亮着的窗',paragraphs:['课程表上没有母亲的名字，却写着一个她认得的电话号码。那是外婆家用了二十年的旧号码，小时候许照背它，背得比自己的生日还熟。','她给母亲打电话，没有先问渡船，只说自己站在旧潮位站。电话那头安静很久，随后传来椅子轻轻挪动的声音。母亲说：“原来那扇窗还在。”','那晚渡船送的是夜校的学生。暴雨把路截断，老梁等潮水退到最浅的位置，替他们点亮了临时码头的灯。十三分钟不是缺失的记录，而是所有人决定等最后一个孩子上船的时间。','许照合上文件夹，没有替任何人补写一个宏大的结尾。她只在扫描件旁留下一行说明：此处曾有人等候。黄昏的海面上，新航标亮起，旧站的窗也仍然亮着。']}
      ],
      9:[
        {title:'未开刃的剑',paragraphs:['进山的第一天，沈微把剑藏在布袋最里面。山口卖茶的妇人仍一眼认出来，问她是寻仇还是拜师。她想了想，说自己来问一个问题。','妇人没有追问，只替她指了指松树上挂着的木牌。牌上写着：桥坏，绕行。沈微沿溪走了半里，看见老人坐在断桥旁削木楔，身边放着一把沾满泥的铁锤。','她报上姓名，又将未开刃的剑取出来。老人只摸了摸剑鞘，便把一截木头递给她。“问题不急。”他说，“先让明早送菜的人过河。”','沈微很久没做过这样慢的活。她握剑的手能稳稳截住落叶，扶着木料时却总找不准受力的地方。天快黑时，她的袖口湿透了，桥上终于多了一块平整的木板。']},
        {title:'茶要趁热送',paragraphs:['第二天清晨，老人交给她一壶茶，请她送到山那边的炭窑。沈微背好剑，走到门口才问：为什么不先教我铸剑？老人说，路上会有人回答。','炭窑里的少年不肯喝茶。他父亲在外谋生，托人带话让他下山，他却认定离开就是认输。沈微坐在门槛上，听他把同一句话说了三遍。','她没有劝。等茶凉一点，她为自己倒了一杯，说起当年第一次离开师门，如何把不舍误当成勇敢。少年终于接过茶，问山口的桥修好了没有。','回程时，沈微身后多了一串脚步。她走得很慢，让那壶没喝完的茶在两人之间，保持一点温度。']},
        {title:'松声作答',paragraphs:['老人将剑放在晨光里，看了很久。他说这柄剑的料很好，开刃不过半日，难的是知道自己要用它守住什么。','沈微本来准备了许多话，关于名声，关于师门，关于一场她从未亲眼看见的旧争执。到了此刻，她只想起桥上试探着走过的老人，和接过茶壶的少年。','“让人能走自己想走的路。”她最后说。老人点点头，把剑交还给她，没有点火。','下山时松声很大。她仍背着一柄未开刃的剑，却不再觉得它轻得没有用。桥那边有人招手，问她要不要留下来吃早饭。']}
      ],
      10:[
        {title:'重力停止之后',paragraphs:['重力环停止时，周宁正在给槐树剪枝。第一滴水从剪刀尖上脱开，没有落下，缓缓停在她眼前，映出一整座倒过来的温室。','维护系统没有发出刺耳的警报，只用平稳的文字说明，轨道站将在七十二小时后撤离。温室里的植物列在最后一批转运名单上，而这棵树的根系，刚好超过标准容器的边缘。','她把剪刀收进工具袋，用一根细绳将自己固定在工作台旁。失去向下的方向之后，枝叶仍朝着灯伸展，像什么也没有改变。周宁忽然有点羡慕它。','站长在通讯里问她还需要什么。她报出旧衣、棉线和十二只空水杯。那头沉默片刻，问是不是要开一场告别会。她说不是，先试着让一棵树学会另一种站立。']},
        {title:'给根一条路',paragraphs:['旧衣被剪成窄条，绕在根部外侧。细小的水珠沿布纤维慢慢走，没有飞散。周宁在地球学过的灌溉方法，在这里忽然成了一种需要重新理解的语言。','夜班工程师把自己的水杯送来。杯底贴着女儿画的小鱼，已经被磨得有些褪色。他说女儿从没见过真正的槐树，只在他寄回去的照片里数花。','两个人用整整六小时搭起网架。没有上下的温室里，绳线向四面伸展，树根被温柔地托在中央，像一座还没决定落在哪里的小岛。','第二次循环结束，叶片终于恢复了光泽。周宁关掉一半照明，给植物留出一个人为的夜晚。窗外地球缓慢转过来，城市的灯正沿海岸次第亮起。']},
        {title:'带走一片树荫',paragraphs:['撤离前一小时，运输员拆掉了温室的门框。新的支架仍比标准货箱大，他看了一眼树，又看了一眼周宁，决定把最后一排空座椅留给它。','周宁没有为胜利欢呼。她逐一检查棉线的湿度，将标着小鱼的水杯固定在主干旁。工程师说，等女儿长大，可以告诉她，自己曾给一棵树借过一条河。','舱门合拢时，一小片槐叶落下。它在气流里翻了一圈，停到周宁袖口。她伸手护住，像接住一个迟到的季节。','返航屏幕上，地面的天气预报说明天晴。她第一次觉得，那不是另一颗星球上的消息，而是一封正在等自己拆开的家信。']}
      ],
      11:[
        {title:'赊账簿上的空白',paragraphs:['林照到茶铺时，槐花已经落了一地。祖母坐在门槛里拣茶梗，面前摆着一本蓝布包角的旧册子。她原以为那是账簿，翻开却看见一页页不大像欠账的记录。','“老周，周四，淡一些。”“裁缝铺，等儿子电话。”“穿灰外套的客人，靠窗。”数字很少，人名旁边倒画着许多小小的圈。祖母说，客人来得久了，谁还记得只算钱。','街口的新路已经动工，茶铺的租期到夏末为止。林照带着电脑回来，想替祖母找个新门面，到了这里才发现，最难搬走的不是桌椅，而是人们习惯推门进来的那一刻。','第一壶茶刚泡开，老周就来了。他没看菜单，自己取了常用的杯子。林照按簿子写的泡得很淡，他抿一口，笑着说：“还是这个味道。”']},
        {title:'雨要等一等',paragraphs:['午后下起大雨，裁缝铺的阿姨提着新做的门帘过来。她说自己量错了尺寸，只好送给茶铺，话说完却熟练地找到了窗框上的旧钩子。','林照请她坐下。电话放在桌子中央，屏幕暗了又亮，始终没有声音。两个人没有聊儿子，只聊今年槐花少，聊门前那只猫总来偷睡午觉。','茶添到第三次，电话终于响了。阿姨接通时的声音很轻，像怕把一屋子的雨惊散。林照转过身擦杯子，给她留出一点安静。','傍晚祖母回来，看见新门帘，摸了摸布边。她在册子里划去一个圈，又补上一句：今天等到了。']},
        {title:'把夏天留下来',paragraphs:['最后一个营业日，林照没有挂告示，只把往常收得很早的灯留到深夜。熟客各带来一样东西：杯子、门帘、一只修好的收音机，还有一张新门面的手绘地图。','新地方离这里两条街，窗外没有槐树。老周说没关系，先种一棵，等它长大。祖母捧着那张地图，第一次没有说搬家太麻烦。','林照取出一本新册子，把旧簿上的名字一个个誊过去。她没有写“结清”，只在第一页写下开门的日期。','夜风吹进来，新门帘轻轻动了动。原来留下一个夏天，并不需要留住每一堵墙。有时只要把茶烧开，让熟悉的人知道，下一扇门仍然为他们开着。']}
      ],
      12:[
        {title:'渡船晚一点',paragraphs:['岛上的雨说下就下。售票员将写着出航时间的木牌翻过来，背面只有三个字：等雨停。他看我把背包往肩上提了又提，笑着说，岛还在那里，不会自己走掉。','候船室没有钟。窗台摆着几盆叶子很厚的花，一个孩子正在数玻璃上的雨道，数到十三便重新开始。我原本安排得满满的三天，忽然空出了一小段。','雨停时，我已经喝完一杯温水，也不再反复确认手机。渡船开出码头，岛从雾里慢慢浮起来，像有人把一封没有写满的信递到我面前。']},
        {title:'修伞人的屋檐',paragraphs:['修伞人的家一眼就能认出。门前晾着七把旧伞，颜色不同，开合的样子也不同，像一群各有脾气的鸟。老人坐在最里面，为一把断了骨架的黑伞缝线。','我问岛上有多少人需要修伞。他说不多，有些伞是从岸上寄来的。人不一定舍不得买新的，只是旧伞陪过一段路，换掉太轻易。','那天下午，我把背包上的裂口也托给他。他补得细密，只收一枚硬币。离开时，他指着西边说，再走一会儿，能看见雨停在海上。']},
        {title:'一小段归途',paragraphs:['第三天早晨，猫沿退潮后的堤岸走，脚步比任何地图都准确。我跟了一小段，停在一家刚开门的早餐店前。老板没有问游客住哪里，只问今天想吃咸的还是甜的。','回程的渡船没有晚点。我靠着窗，看岸上的人提着菜篮慢慢走远，忽然不太急着把这三天整理成某种收获。','有些地方的用处，不过是让你重新愿意回家。船靠岸时我这样想，将那枚没有用完的车票，好好夹进了书里。']}
      ],
      13:[
        {title:'借灯的人',paragraphs:['城门落锁以前，送药人只差一条巷子。雨却把药铺前的石桥淹了。他站在废驿站门口，敲了三次门，听见里面有人拖着脚步慢慢靠近。','老人将一盏灯递出来，灯纸薄得能看见骨架。“借你到天亮。”他说，“路上的人若问，就说替我送一声问候。”','送药人没有明白这句嘱托。走出街口才发现，灯光照到的地方，多出一条早已封起的旧路，青石干燥，仿佛雨一直没有落在那里。']},
        {title:'桥那边的名字',paragraphs:['桥头坐着一位梳辫子的姑娘，手里捏着半张船票。她问送药人，驿站的灯是不是还亮着。他答是，她便放下心，指给他一条能绕过积水的小巷。','走到巷口，姑娘忽然叫住他，让他替自己带回一句话：不是不回来，是船一直没到。送药人记下了，没有追问她等了多久。','药终于送到，病中的孩子睡得很安稳。灯火照在窗纸上，像一只还未远去的船。送药人握紧灯柄，决定回程不再走得那样快。']},
        {title:'天亮以前',paragraphs:['老人听见姑娘的话，久久没有抬头。他从抽屉里取出另外半张船票，两张纸的缺口，竟能在灯影里合得严丝合缝。','他没有请求送药人再跑一趟，只为对方倒了碗热水。晨鼓响起时，驿站外的旧路慢慢隐去，石桥重新露出湿漉漉的栏杆。','送药人离开以后，老人把灯挂到门外。有人经过，发现那间多年没有开门的驿站，第一次在白天也留着一盏灯。']}
      ],
      14:[
        {title:'来自树荫的影像',paragraphs:['退休以后，陆衡每天都给楼下的树浇一壶水。城市树木档案系统忽然发来一段影像：三十年后的同一棵树，一个男孩站在树荫里，举起一只修好的旧怀表。','系统说明，那是未来的照护人留给上一任的问候，时间误差已经核对。陆衡反复看了一遍，在男孩低头的动作里，认出自己年轻时的习惯。','他没有急着问男孩是谁。第二天早晨，他把水壶装满，先去看树下那一小圈昨天才松过的土。']},
        {title:'修好一小段时间',paragraphs:['怀表躺在抽屉里十七年了。陆衡将零件逐一摊开，发现断掉的不是最难配的游丝，而是一枚很小的固定螺钉。他找了整个下午，在旧工具箱里找到替代件。','树木系统问他是否录制回信。他把修好的怀表放在树旁，镜头里没有自己，只录下风吹过新叶的声音。','他对着镜头说，东西已经修好了，等你有空来拿。说完觉得这句话很寻常，却又找不出更合适的。']},
        {title:'把明天浇透',paragraphs:['城市接连下了四天雨，陆衡没有浇水，却照常下楼看树。有个上班的女孩问他，是不是在等谁。他说，也许是在等树再长大一点。','第五天系统送来回复。男孩把怀表贴近镜头，秒针走得很稳。画面之外，有人笑着催他回家吃饭，声音像极了陆衡的女儿。','陆衡收起终端，没有保存第二份影像。树荫落在他的鞋面，他终于相信，自己认真过好的每一个今天，都可能成为别人安稳的明天。']}
      ]
    };
    const sourceTemplates = [
      {id:'lamp',name:'琅灯书房',group:'文学',url:'https://lamp.modu.example/',local:true,searchCapable:true,discoverCapable:true,searchEnabled:true,discoverEnabled:true,updatedAt:20261201,inventory:[8,1,11,7,5,12,3,6,14],picker:true,sections:[{title:'循着题材走',entries:[{id:'harbor',title:'海港与悬疑',ids:[8,1,7,12]},{id:'daily',title:'街巷与日常',ids:[11,5,7,14]},{id:'journey',title:'山海行记',ids:[3,6,12]}]},{title:'书房每周小选',entries:[{id:'weekly',title:'本周常读',ids:[8,11,7,5,1,12],rank:true},{id:'finished',title:'一口气读完',ids:[11,5,12,7]}]}]},
      {id:'pine',name:'松风文库',group:'江湖',url:'https://pine.modu.example/',local:true,searchCapable:true,discoverCapable:true,searchEnabled:true,discoverEnabled:true,updatedAt:20261201,inventory:[9,2,13],sections:[{title:'檐下藏书',entries:[{id:'martial',title:'江湖行旅',ids:[9,13]},{id:'ancient',title:'古城异闻',ids:[2,13,9]}]},{title:'行客书榜',entries:[{id:'new',title:'新到文库',ids:[13,9,2],rank:true},{id:'whole',title:'已成全卷',ids:[9,13]}]}]},
      {id:'star',name:'星舟档案',group:'幻想',url:'https://star.modu.example/',local:true,searchCapable:true,discoverCapable:true,searchEnabled:true,discoverEnabled:true,updatedAt:20261201,inventory:[10,4,8,14],sections:[{title:'观测站',entries:[{id:'orbit',title:'轨道与花园',ids:[10,14,4]},{id:'echo',title:'远航回声榜',ids:[4,10,8],rank:true}]}]},
      {id:'paper',name:'纸间索引',group:'综合',url:'https://paper.modu.example/',local:true,searchCapable:true,discoverCapable:false,searchEnabled:true,discoverEnabled:false,updatedAt:20261201,inventory:[8,9,10,11,13],sections:[]},
      {id:'slow',name:'慢页茶屋',group:'日常',url:'https://slow.modu.example/',local:true,searchCapable:false,discoverCapable:true,searchEnabled:false,discoverEnabled:true,updatedAt:20261201,inventory:[11,5,12,14],sections:[{title:'一盏茶的工夫',entries:[{id:'tea',title:'槐荫下坐坐',ids:[11,5]},{id:'rain',title:'雨天读散文',ids:[12]}]},{title:'店主手记',entries:[{id:'tomorrow',title:'留给明天',ids:[14,11]}]}]},
      {id:'old',name:'旧渡藏书',group:'文学',url:'https://old.modu.example/',local:true,searchCapable:true,discoverCapable:true,searchEnabled:false,discoverEnabled:false,updatedAt:20261201,inventory:[8,12,1],sections:[{title:'渡口旧藏',entries:[{id:'sea',title:'海的来信',ids:[1,8,12]}]}]},
      {id:'flow',name:'流光试验室',group:'幻想',url:'https://flow.modu.example/',local:true,searchCapable:true,discoverCapable:false,searchEnabled:true,discoverEnabled:false,dynamicDiscover:true,updatedAt:20261201,inventory:[10,14],sections:[]}
    ];
    const sampleSource = {id:'south',name:'南窗小集',group:'日常',url:'https://south.modu.example/',local:true,searchCapable:true,discoverCapable:true,searchEnabled:true,discoverEnabled:true,updatedAt:20261224,inventory:[8,11,14],sections:[{title:'窗边小选',entries:[{id:'tide',title:'潮声与旧事',ids:[8]},{id:'tea',title:'一壶茶的日常',ids:[11]},{id:'tomorrow',title:'寄往明天',ids:[14]}]}]};
    // 数据契约（第一轮改版）：bookSourceType 标记书源类型，0=文本、2=图片/漫画。
    // 现有 7 个本地示例源与单源样例均为文本源，与文件末尾的图库漫画样例源 tukuComicSource（bookSourceType: 2）并列。
    sourceTemplates.forEach(source => { source.bookSourceType = 0; });
    sampleSource.bookSourceType = 0;
    const chapterTitles = ['雾中的来信','旧邮局的钟','海盐与纸张','未寄出的名字','南岸的修船人','雨停以前','第三次潮汐','旧地图上的岛','风从灯塔来','留在窗边的光','一封没有日期的信','灯塔来客','海面之下','错过的航班','沿岸而行','冬日的明信片','听见远方','拾贝的人','昨日的船票','雾散的清晨','最后一班渡轮','一盏灯的距离','潮声作答','等一场晴天','回到那年夏天','邮差的口信','北方的雪','未完成的航线','靠岸','藏在信里的春天','有人为你留灯','所有来信，终会抵达'];
    const proseByBook = {
      1:[
        '雾是在黄昏时分漫上来的。起初只是海面上一层薄薄的白，像有人不经意间，将温热的茶气呵在了玻璃上。后来，码头的缆绳、栈桥的尽头，连同远处那座沉默的灯塔，都慢慢隐进了雾里。',
        '林见坐在修复室的窗边，将最后一小片薄纸贴在信封的裂口上。纸纤维在灯光下细得近乎透明。他屏住呼吸，等浆糊一点点干透，仿佛稍微急一些，就会惊动藏在字迹里的往事。',
        '门上的铜铃响了。不是风吹的那种轻响，而是两声清楚的、带着犹豫的叮当。',
        '来人穿着深灰色的旧雨衣，衣角沾着细小的水珠。他站在门口没有立刻进来，目光先越过一排排木抽屉，落在窗外已经看不见的海面上。',
        '“这里还收寄信吗？”他问。声音不高，像是走过了很长的路，已经不太确定该用多大的力气说话。',
        '林见放下镊子。“邮局搬到新街了。不过，你要是有旧信需要修，我可以看看。”',
        '那人点了点头，却没有走。他从雨衣内侧取出一个扁平的铁盒，盒盖上的蓝色油漆已经剥落，只剩下一小块颜色，像阴天里忽然露出的海。',
        '铁盒里是一封信。信封比林见想象中更干净，没有邮票，也没有邮戳。正面用墨水写着一个名字，他认得那个笔迹。',
        '那是外婆的字。',
        '窗外，一声船笛缓缓穿过雾。林见忽然想起小时候，外婆总在每个星期四的傍晚去一趟海边。她说是去看潮水，但他从来没见她带回来过一枚贝壳。',
        '“这封信是什么时候写的？”林见抬起头。',
        '“在灯塔熄灭以前。”那人说完，仿佛终于卸下了肩上某样看不见的东西。他将雨衣的袖口卷起一小截，手腕上有一道被岁月磨淡的旧伤。',
        '墙上的挂钟恰好走过六点。林见的手指停在信封边缘，没有拆开。修复了那么多别人的信，他头一次觉得，一张纸也可以这么重。',
        '那人却笑了。那是一个很轻的笑，像长久阴雨之后，屋檐上终于落下的最后一滴水。',
        '“别着急。”他说，“她等了三十年，不差这一个黄昏。”',
        '雾又厚了一些。修复室的玻璃映着桌上的灯，暖黄的一小团，像一艘还没有决定出发的船。林见把铁盒往灯下移了移，终于看见盒底刻着一行细小的字：潮水会带走一切，也会送回一些。'
      ],
      2:[
        '暮鼓落下最后一声时，青石路上的雨还没有停。陆青将灯铺的木门掩到一半，忽然看见门槛外站着一双干干净净的布鞋。长安下了三天雨，竟有人能一路走来，不沾半点泥。',
        '“修灯。”那人说。他掌心托着一盏纸灯，灯罩已经泛黄，边角却完好得出奇。上面画的不是花鸟，而是一条她从未见过的长街。',
        '陆青没有急着接。师父说过，来路不明的灯，要先问它照过什么地方。可她话还没出口，纸灯里就传出了一声极轻的叹息。',
        '雨水沿屋檐排成一串细珠，远处的坊门正在缓缓合拢。她抬头看了一眼天色，又看了看那人空荡荡的身后，终于侧过身，让出半扇门的距离。',
        '“进来吧。”她说，“雨停以前，总能想出办法。”',
        '长街上的灯次第亮起。唯独柜台上这盏旧灯，还在等一个记得它的人。陆青取来最细的竹篾，像往常那样先为客人倒了一碗热茶。'
      ],
      3:[
        '走过第三道山梁，手机便没有了信号。起初我还不时将它拿出来，站在石头上朝不同的方向举一举。后来，看见一只灰雀落在山茶枝头，我忽然觉得，这件事也可以不那么着急。',
        '山路沿着溪水向上。昨夜落过雨，石阶湿润，苔藓像一匹舒展开的旧绸。每走一小段，就有细碎的水声从蕨叶后面传出来，好像山在轻轻清嗓子。',
        '茶铺没有招牌。老人坐在竹椅里，把一篓刚采下的叶子摊到簸箕上。我问前面还有多远，他没有回答，只指了指旁边空着的椅子。',
        '水烧开了。壶盖被蒸汽托起，叮叮地碰着壶口。我坐下来，才发现自己的鞋带不知什么时候松了。山风从门前经过，带走了额头上最后一点汗意。',
        '“不赶路了？”老人问。我笑着摇摇头。茶汤清亮，杯底沉着两片完整的叶子，像溪水里并排停着的小船。',
        '那天我没有走到地图上的终点。但往后的许多个下午，我都记得那杯茶的温度，和山中一段什么也没有发生的时光。'
      ],
      4:[
        '回声抵达的时候，地球上的海已经进入冬季。档案室里只有温宁一个人，她正给一批旧声轨编号，耳机中忽然出现了一阵不属于任何已知频段的潮汐。',
        '波形很安静，每隔十一秒轻轻起伏一次。她调出数据库里所有海岸的声音，没有一处能够匹配。那段声音来自四十年前失去联系的远航探测器“微光”。',
        '屏幕右下角的时间没有错，校验码也完整无缺。她反复听了七遍，在第八遍时，终于听见浪声背后，有一个像是在笑的孩子。',
        '温宁摘下耳机。窗外的轨道运输船缓缓驶过，舷灯在玻璃上留下笔直的光痕。这一切本该只是一个值得记录的异常。',
        '可那个笑声，她在很久以前听过。',
        '她将音频存入一个新的文件夹，没有写日期，只写下两个字：归途。那是她第一次觉得，漫长的宇宙距离，也许并不完全由光年来计算。'
      ],
      5:[
        '花店重新开门的那天，春天还没有来。温禾搬开门口的空花桶，发现去年冬天留下的一盆枯枝上，竟然冒出了一点浅绿色。',
        '她站在那里看了一会儿，将花桶又往旁边挪了半步。街对面的早餐铺升起白汽，有人骑着自行车经过，车篮里装着一捆还带着露水的青葱。',
        '第一个客人没有买花。她是一位住在楼上的老太太，下楼时顺便带来了一小袋自家包的点心，说是庆祝这条街终于又有了一点颜色。',
        '“可我还没进花呢。”温禾有些不好意思。老太太摆摆手，目光在她新擦过的玻璃上停了一下：“人回来了，就有颜色了。”',
        '那天后来下了很小的一场雨。她没有关门，只搬了一把椅子坐在屋檐下，慢慢吃完了那袋已经不太热的点心。',
        '风从街口转进来，带着一点新翻泥土的气息。她低头看那盆枯枝，忽然想起，自己已经很久没有认真等过什么了。'
      ],
      6:[
        '第一场雪比记录里的时间早了整整九天。顾远推开观测站的门，风裹着细小的冰晶扑面而来，天地间的界限只剩下一条极淡的灰线。',
        '他将温度计上的浮雪拂去，在记录本上写下清晨六点的数据。墨水出得很慢，每个数字都需要耐心描两遍。山下寄来的那支旧钢笔，竟比最先进的仪器更怕冷。',
        '回屋后，他先给炉子添了两块木柴，又把窗台上的小盆栽转了半圈。植物的叶子已经落尽，枝干却还倔强地朝着光。',
        '无线电里传来值班员模糊的问候。顾远按住通话键，说一切正常。他想了想，又补了一句：“雪很好看。”',
        '对面安静了几秒，随后传来一阵笑声。那笑声走过层层山谷，在有些失真的电流里，显得格外明亮。',
        '午后，云层裂开一道窄缝。雪峰在短暂的阳光里露出轮廓，像一封终于拆开的、来自遥远季节的信。'
      ],
      7:[
        '巷子里的路灯坏了以后，书店便每天早半个钟头亮灯。许知南将那盏绿色灯罩的旧台灯移到窗边，暖黄的光穿过玻璃，刚好能照见门前的三级石阶。',
        '他并不急着修好路灯。那些赶着回家的人，因为这一小片光，偶尔会放慢脚步，看一眼橱窗里每周换一次的书。',
        '周四傍晚，一个背着大书包的女孩推门进来。她没有往书架走，而是从外套口袋里取出一张折了四折的纸，小心地摊在柜台上。',
        '纸上是用铅笔抄下的一段话，字迹有些歪，最后一行被水晕开了。她问：“这里有没有一本书，里面是这样的句子？”',
        '许知南看了很久。他认得这段话，也认得纸角上那枚褪色的蓝印。那是十七年前，他第一次给书店刻的印章。',
        '“有的。”他说着，绕过柜台，走向最里面那排书架。“不过，这本书的故事，可能比你想的还要长一点。”'
      ]
    };
    const harborChapters = [
      ['清晨的雾还没有散，林见便听见了旧邮局的门被敲响。送信的人没有等他开门，只把一个牛皮纸袋放在台阶上，脚步声很快消失在巷口。','纸袋里是一封没有收件地址的信。信封边缘浸过水，干了以后留下浅褐色的潮线，像地图上某条突然中断的海岸。','他将信放到窗边。逆着光，纸背浮出一道模糊的铅笔痕迹：雾起时，不要离开港口。'],
      ['旧邮局的钟停在四点十七分，已经二十多年了。林见小时候以为，每一座不走的钟，都替某个人守着一个不肯过去的下午。','他踩上木梯，取下钟后积灰的盖板。里面没有坏掉的齿轮，只有一小块被折起的船票，卡在摆锤经过的地方。','船票上的日期，正是外婆第一次来到这座海港的那一天。他小心抽出票根，钟摆轻轻一晃，替寂静的屋子敲了一声。'],
      ['修复室里有海盐的味道。那不是从敞开的窗外飘来的，而是藏在纸页纤维里，只有遇到温水才会慢慢醒过来的气息。','林见在放大镜下辨认那些几乎褪尽的字。信的主人说，船上的水手把家书放在最靠近心口的衣袋，风浪再大，也舍不得移开。','他停下手，将桌上的茶换成了一杯清水。对待一张走过远路的纸，也许最先需要的不是技艺，而是足够的耐心。'],
      ['信里的名字被水浸去了半边，只剩下一个清楚的“禾”字。林见翻遍了旧邮局留下的登记簿，在最后一册的页脚，看见一行很轻的批注。','“查无此人，留待再访。”落款是三十年前的老邮差。批注下面，又有另一种笔迹补了一句：“人还在，只是换了住处。”','窗外的巷子正在醒来。他拿起外套，将那页登记簿拍在脑海里，决定去找仍记得这两种字迹的人。'],
      ['南岸的修船人姓何。他的院子里放着许多只修好一半的船，木屑落在石地上，远远看去，像铺了一层干燥的秋叶。','老人听见“青禾”这个名字，手中的刨子停了下来。他没有问林见从哪里听说，只指了指院墙边那只盖着帆布的小船。','“你外婆坐过它。”他说，“那时候，她总嫌船慢。”老人揭开帆布的一角，船头上还留着一朵褪了色的白花。'],
      ['雨下到午后，港口只剩下水声。林见在修船人的屋里喝了一碗姜茶，听老人说起那年迟迟没有归航的货船。','“不是每一次失约，都是有人忘了。”老人把茶碗推近了一些，“海上有太多事，岸上的人只能等。”','等雨停时，林见没有马上起身。他看着门槛外被冲洗干净的石阶，第一次明白外婆为什么总把窗边的椅子留空。'],
      ['旧海图上，港口一天应该有两次明显的涨潮。但外婆的笔记里，每逢星期四，便会出现第三条更细的曲线。','林见沿着曲线描下去，发现它并不记录潮水高低，而是连接了一串船只靠岸的时间。有些相隔数月，有些整整错过一年。','他将最后一个日期圈出来。那一天，灯塔停止了工作。记号旁边，外婆只写了四个字：还会再来。'],
      ['地图上的小岛没有名字，只有一枚淡得快要看不见的红点。渡船售票员说，那地方早就没有人去了，码头也被潮水泡坏了。','林见把地图摊在柜台上。女人俯身看了很久，从抽屉里找出一张旧照片：一座白房子，窗前站着两个模糊的人。','“路没有断。”她说，“只是去的人少了。”她在纸背写下一个电话号码，又将照片小心放回原处。'],
      ['下午，风从灯塔的方向吹来。林见沿着防波堤走，海水拍在堤脚，碎成一层一层的白。塔门的锁已经生锈，门上却没有多少灰。','门边放着一只新换的玻璃瓶，里面插着两枝野花。瓶底压着一张纸，纸上的字和船票背面的笔迹完全相同。','他正想弯腰，塔里忽然传来一声轻响。像有人将一把椅子，从窗前挪开了一点。'],
      ['外婆走后，林见一直没有动她窗边的矮柜。那个傍晚，他终于拉开最下面一层抽屉，里面整整齐齐地放着三十二张明信片。','每一张都是同一座灯塔，不同季节，不同光线。有一张拍在冬天，雪落在塔顶，看上去像一枚尚未盖下的邮戳。','明信片背面没有一句问候，只有日期。他把它们排在桌上，窗外最后一点日光恰好落在第三十二张的空白处。'],
      ['没有日期的信，原来写在一张旧菜单背面。林见在纸角认出了那家已经关门的小餐馆，外婆曾在那里做过很多年的工。','信里没有提等候，也没有提离别。她只写新来的厨师总把鱼煎老，门前的梧桐开始掉叶子，还有一只白猫每天准时来讨饭。','正是这些不起眼的小事，让他读到最后忽然红了眼眶。原来，一个人最想寄出去的，常常只是自己的日常。'],
      null,
      ['来客离开以后，铁盒仍放在灯下。林见拆开信封，发现信纸下面还衬着一张薄薄的透明胶片，上面是几条难以分辨的暗线。','他将胶片贴在玻璃上，借街灯去看。暗线慢慢拼成一艘船的轮廓，船舱下方标着一个数字，像是谁不愿遗忘的坐标。','海面上没有任何异样。可他知道，自己熟悉的这片海，从来不只有看得见的那一面。'],
      ['车站广播第三次提醒候车，林见仍站在出口处。手机里是改签成功的通知，屏幕亮了一会儿，又慢慢暗下去。','原本这个时候，他应该已经离开海港，去另一座城市接那份新的工作。可铁盒里的信只读了一半，留下的故事也还没有人听完。','他拨通电话，认真解释了自己的决定。对方没有责备，只说：“那就先把重要的事做完。”'],
      ['林见从南岸走到北湾，拜访了五个曾在旧船上工作的人。每个人记得的都不一样，有人说起风浪，有人只记得某一顿格外好吃的晚饭。','在第五间屋子里，他看见墙上挂着外婆的照片。照片中的她很年轻，站在船边笑着，手里举着一封刚刚收到的信。','老人把照片取下来，轻轻擦去玻璃上的灰：“她说，那时候终于有人愿意听她讲家乡了。”'],
      ['第一场冷空气到来的清晨，旧邮局收到一张冬日明信片。寄件人没有留名字，只在背面画了一棵枝叶很稀的树。','林见认出了那棵树。它长在灯塔后面，风大的时候，所有枝条都朝着港口的方向倾斜，像一只始终没有放下的手。','他披上围巾走出门，发现邮筒旁放着一个还温热的纸包。里面是两块豆沙饼，和外婆过去买给他的一模一样。'],
      ['电话接通时，林见先听见了很长一段风声。海岛上的信号不好，来客的声音断断续续，却比上一次见面时轻快了一些。','“今天看见太阳了。”对方说。他们没有谈那封信，只说起各自窗外的天气，好像已经这样通话很多年。','挂断以后，林见仍握着电话。远方第一次不再像地图上的一个点，而像一间有人正在烧水的屋子。'],
      ['退潮后的沙滩上，孩子们弯腰寻找贝壳。林见跟着老邮差走到浅滩尽头，那里有一块被海水磨圆的礁石。','“她常坐在这里。”老人说，“也不说话。有时候我路过，她就请我把当天没有送出去的信给她看看。”','林见蹲下来，在石缝间找到一枚细小的白贝。它不够完整，却被岁月磨得很温润。他将它收进口袋，没有再追问。'],
      ['船票背面写着两个人的名字，其中一个已经被划去。划痕很轻，像写字的人在落笔的最后一刻，又改变了主意。','修船人看了一眼，叹了口气。那年他们约好一起离开港口，临上船时，岸上却传来家里有人生病的消息。','“没有谁对不起谁。”老人说，“只是人生有时候，会在同一条路上，替两个人安排不同的去处。”'],
      ['雾散的时候，整座海港像被重新擦拭过。林见推开窗，看见对面屋顶的猫正在晒太阳，晾衣绳上的白衬衫被风鼓得很满。','他把修好的信一封封装回信封。原来那么多模糊不清的字，如今都能辨认了。只有一处留白，他决定不去补。','有些事不必替前人说尽。把纸页修复到能够继续被阅读，就已经是他能送出的最好心意。'],
      ['末班渡轮的引擎声很轻，靠岸时，船上的灯在水面拖出一条细长的路。林见站在码头，看见来客提着那件灰雨衣走下来。','这一次，他们没有寒暄。来客把一小把钥匙交到他掌心，说岛上的房子一直有人照看，屋后那棵树今年还结了果。','林见握住钥匙。金属有些凉，却不像第一次拿到铁盒时那样沉。他知道，自己终于可以替外婆去看看了。'],
      ['灯塔内部比林见记忆里更窄。旋转的台阶一层层往上，墙上的小窗每隔几步便漏进一片海光。','来客走得很慢，偶尔停下来，摸一摸扶手上旧漆的裂缝。到达塔顶时，他从衣袋里取出一枚早已停产的灯泡。','“以前，岸上的人只要看见这盏灯，就知道还有地方可以回去。”他说。林见没有接话，只将窗上的盐霜擦开了一块。'],
      ['信的最后一页，外婆写道：你不用急着回来，我把日子过得很好。春天种了葱，夏天修了窗，到了秋天，也学会了一个人收拾院子。','读到这里，来客转过脸看向海面。林见终于明白，那不是一封催促，也不是一封责怪，而是一封愿意放下等待的信。','塔外的潮水正缓缓上涨。许多年前没有说出口的话，终于被这个普通的黄昏，一句一句接住了。'],
      ['港口接连下了一周的雨。林见取消了去岛上的计划，把修复室里漏水的地方都补了一遍，又给旧邮筒重新刷了漆。','他原以为等待是一件难熬的事。可当每天都有细小的工作要做，日子便也有了自己的形状，不再只朝一个遥远的日期流去。','第八天清晨，他醒来时闻见晒热的木头气味。窗外，一整片明亮的天空，正安安静静等着他。'],
      ['岛上的白房子还在。窗框刷过新漆，屋前那条小路被人认真扫过，石缝里长着很矮的草。','林见站在门口，忽然想起外婆讲过的那个夏天。她说，海那边的黄昏很长，长到可以把一封信写了又改，最后仍觉得没有说完。','屋里没有惊人的秘密，只有一张桌子、两把椅子，和一柜子保存完好的旧书。他坐下来，觉得这里适合给人写信。'],
      ['老邮差来的时候，林见正在给窗框打磨毛刺。老人坐在门前，认真喝完一杯茶，才说自己终于想起了那句被忘记的口信。','“她说，别总回头看，要好好过现在的日子。”老人有些抱歉，“当年太忙，后来又觉得，不如让她亲口说。”','林见放下砂纸。他想告诉老人，这句话其实已经送到了，在那些修好的信里，也在所有被认真保留下来的小事里。'],
      ['从北方寄来的照片上，雪落在一座陌生城市的街头。来客在信里说，他去见了许多年没有见过的女儿，也终于有勇气讲起旧事。','林见把照片夹在外婆的笔记本中，没有急着回信。他先去买了一张厚一点的信纸，又在邮票柜前认真挑了很久。','他想写的并不多，只是港口天气转冷，修船人的小狗学会了看门，还有那座灯塔，已经有人开始修了。'],
      ['航线图铺满了整张桌子。新的技术员说，灯塔重新点亮以后，不一定还承担过去那样重要的导航工作，但它可以留下。','林见看着地图上密密的线，想起外婆当年那张只有几笔的手绘图。人寻找方向，原来并不总需要最精确的坐标。','他在修缮申请的最后一页签下名字。笔尖划过纸面，声音轻得几乎听不见，却让一条断了多年的航线，重新接上了岸。'],
      ['来客再次抵达港口时，没有带铁盒。他提着一袋橘子，站在修复室外，问林见有没有空一起吃顿晚饭。','他们去了那家重新开张的小餐馆。厨师还是把鱼煎得有些老，但米饭很香，窗外的海也平静得恰到好处。','饭吃到一半，来客说，他想在港口住一段时间。林见点点头，将茶壶移近了一些，像是早就知道会听到这句话。'],
      ['旧院子里长出了第一丛新草。林见将外婆留下的花盆搬出来，换上松软的土，给每一盆都写了一张小小的标签。','他没有按笔记本上的日历等到某一天。阳光好的时候就浇水，雨大的时候便搬回檐下，忙完了坐在门边看看。','许多年前，那些信里反复提到的春天，终于在一个没人特别留意的早晨，走进了这座院子。'],
      ['灯塔亮起的晚上，码头没有安排庆祝。几个邻居端着茶，修船人带来一把折叠椅，大家站在各自熟悉的位置，看光缓缓掠过海面。','来客把灰雨衣搭在椅背上，向林见讲起外婆年轻时第一次爬上塔顶的样子。她怕高，却还是站在窗边，认真望了很久。','“她说，总得有人留一盏灯。”他说。风将这句话带向海上，也带回了岸边每一个安静听着的人。'],
      ['最后一封信修好的那天，林见给自己也写了一封。没有写将来要到哪里，也没有写必须完成什么，只记下窗外此刻的天气。','他写，港口的雾又来了，但灯还亮着。旧邮局的钟已经修好，院子里多了一把椅子，明天也会有人推门进来。','信封上没有收件人。他将它放进最上层的抽屉，关上灯走到街上。远处，有人正站在那片暖黄的光里，等他一起回家。']
    ];
    const readingChapters = book => book.imagePage?1:extraStories[book.id]?.length || (book.id===1?32:6);
    books.forEach(book=>{if(book.id>1&&book.id<=7)book.chapter=book.id===2?1:book.id===3?3:book.id===5?5:0;});
    // 数据契约（第一轮改版）：status 为独立字段（'连载中' | '已完结'），不是 tag 文本；由 complete 派生并保留 complete 以兼容现有渲染（03-discover.js / 05-detail.js 仍读 complete）。
    // 同时补 { name, coverUrl, bookUrl } 结果字段别名（name/coverUrl 对应 title/art；本地文本源无 bookUrl，置空字符串）。
    books.forEach(book => {
      if (!book.status) book.status = book.complete === false ? '连载中' : '已完结';
      if (book.name === undefined) book.name = book.title;
      if (book.coverUrl === undefined) book.coverUrl = book.art || '';
      if (book.bookUrl === undefined) book.bookUrl = '';
    });
    const shortStoryPassages = {
      2:[
        null,
        ['来客将纸灯放到柜台上，灯里的长街忽然亮起一盏小窗。陆青俯下身，看见窗里有人正在磨墨，桌上放着和她面前一模一样的茶碗。','她抬头去看客人。对方避开了她的目光，只说这盏灯坏了太久，许多人已经忘记回家的路。','铺子外的雨渐渐小了。陆青拿起师父留下的细竹针，决定先修好那个破损的窗角。'],
        ['坊门后没有守卫，只有一条落满槐花的窄路。灯里的光照在门槛上，恰好显出半枚已经被磨平的脚印。','陆青按照灯上的图样走了三十七步，在一堵墙前停下来。墙后有人轻轻问：“今年的槐花，开得还好吗？”','她没有害怕。她忽然想起师父教过的一句话：问时节的人，往往已经等了很久。'],
        ['纸上的长街缺了一座桥。陆青用最薄的桑皮纸补好桥身，又用淡墨画出栏杆。灯火穿过去，墙上慢慢多出两个人并肩的影子。','来客站在门边，一直不肯坐下。他说，桥断的那一天，他答应过一个人，天亮以前一定回来。','“那就把灯提稳。”陆青说，“路修好了，总要有人先走。”'],
        ['雨里有许多相似的灯。陆青一盏盏认过去，终于在桥头找到那盏最旧的。它没有照出长街，只照见一个姑娘正在认真叠伞。','来客停下脚步，过了许久才叫出她的名字。姑娘笑着回头，像只是比约好的时辰多等了一小会儿。','陆青悄悄将灯放在桥边。有人重逢的时候，不必再用太亮的光。'],
        ['天快亮时，陆青回到灯铺。柜台上的茶已经凉了，纸灯却恢复成最普通的模样，只画着几片月下的屋檐。','她将它挂在门前，收好竹针与浆糊。第一声晨鼓传来，街上开始有人推车、叫卖，昨夜的故事像雨一样慢慢退去。','但每当月光落在灯上，她仍能看见那座小桥。桥上有人慢慢走着，终于不再错过彼此。']
      ],
      3:[
        null,
        ['溪水到了转弯处，忽然安静下来。我沿岸坐了一会儿，才发现浅水里有许多细小的鱼，它们并不逆流，只在阳光能照到的地方停着。','路上遇见一个背竹篓的少年。他告诉我，前面的桥修好了，往山里去的人却比从前更少。说完，他将一颗青李放在我手心。','李子很酸。我一边皱眉一边笑，听他走远时吹起口哨，声音落在溪谷里，久久没有散。'],
        ['茶铺的门从来不上锁。老人说，山里需要避雨的人，不能总等主人回来。我在墙边看见一排大小不一的杯子，每一只都用得很旧。','他请我挑一只。我选了最不起眼的那只，杯口有一道细裂纹，握在手里却比想象中温润。','“留下来喝一杯吧。”老人说。我坐下，终于不再去计算今天还剩多少路。'],
        ['茶叶在水里慢慢舒展，像山路在地图上显出轮廓。老人没有介绍产地，只说这批叶子采在雨前，山风还带着一点冷。','我喝得很慢。屋外，少年把竹篓放下，坐在台阶上替一只沾泥的小狗擦脚。没有人问时间，也没有人催促水壶。','那一刻，我忽然知道了自己为什么走到这里。不是为了离开什么，只是为了重新学会安静地坐着。'],
        ['竹林里的风不是一起吹来的。先是高处几根竹梢轻轻点头，随后是一整片细密的沙响，最后才落到人的衣袖上。','我跟着少年去取泉水。回程时，他指给我看一条几乎被草盖住的小径，说小时候最喜欢从那里绕路，因为能多看一会儿夕阳。','我将水桶换到另一只手，问他今天可不可以也绕一下。他笑着走在前面，没有再问我赶不赶时间。'],
        ['夜雨落在瓦上，声音有轻有重。我住在茶铺后面的小房间，窗外没有灯，只有偶尔被闪电照亮的山影。','老人把一壶热水放在门边，说山里没有什么好招待，只能让客人睡个安稳觉。我道了谢，却舍不得立刻闭眼。','第二天离开时，我没有拍照。许多年后，那段雨声仍留在心里，清楚得像昨夜刚刚听过。']
      ],
      4:[
        null,
        ['声音档案室保存着人类留下的许多小事：已经消失的车站广播、老式电梯的叮声，以及最后一间手工钟铺关门前的清晨。','温宁在这些声音之间查找那段笑声。她以为自己需要一份精准的频谱，最后却在一盘旧家用录音里停住了。','录音的标签写着她母亲的名字。那一年，母亲还没有加入“微光”计划。'],
        ['坐标落在一片从未命名的空域。观测站反复校准，所有结果都指向同一个地方，像有人隔着遥远的黑暗，替他们点亮了一枚路标。','温宁提交了远航申请。审核员问，她期待在那里找到什么。她想了很久，没有提理论，也没有提发现。','“我想知道，”她说，“那个声音是不是也在等待回答。”'],
        ['第八遍播放时，温宁听见笑声后面还有一句话。那句被潮汐掩盖了很久的话，轻得像人在梦中喊另一个人的名字。','她调低低频，让旧声轨与新信号并排播放。两段波形在同一秒里缓缓重合，随后一起归于安静。','母亲留下的最后一段记录，并不是告别。它是一句最普通的叮嘱：回去以后，记得看看海。'],
        ['最后的观测者是一台快要耗尽能源的机器。它在没有日出的地方运行了四十年，将每一次有规律的振动都认真记下。','温宁向它发送一声问候。很久以后，屏幕上出现了一行不完整的回复：已保存，等待送达。','她终于明白，它并没有发现新的海洋。它只是把人类带去的那一点回忆，守到了有人愿意来接的时候。'],
        ['返航途中，温宁为档案室录下新的声音。舱门轻轻合拢，循环水从管道流过，远处有人在修一只不肯发声的旧闹钟。','她不再急着判断这些声音是否重要。那些曾被留下的小事，或许会在很久以后的某一天，成为另一个人回家的方向。','地球进入视野时，她打开最后一段录音。潮声很轻，像宇宙终于学会了回答。']
      ],
      5:[
        null,
        ['新做的招牌还没送到，温禾便用粉笔在门口写下“今日开门”。她写了两遍，第二遍把字放慢，才发现自己的手不再像刚回来时那样发抖。','隔壁的修鞋匠搬来一只旧木架，说是年轻时自己做的，放花刚好。她擦去浮灰，看见木架背面留着一行小小的日期。','街上没有人特别庆祝，但一整天里，总有人顺路走进来坐一会儿。'],
        ['老太太送来的点心有四种形状。她说自己一个人在家，做少了不顺手，做多了又吃不完，正好楼下有人能替她分担。','温禾挑了最小的一块，咬开时闻见红豆和桂花的香。她想起小时候母亲总说，邻里之间最好的问候，是一句“你吃了吗”。','她从花桶里挑出一枝最早开放的花，认真包好，请老太太带回家。'],
        ['檐下的雨落得很密。一个忘记带伞的学生站在门边，温禾将椅子往里移，让他坐着等。','学生说学校的作文要写春天，可今年一直很冷，他不知道该写什么。温禾指了指门口那盆新叶，问他愿不愿意从一个很小的地方开始。','雨停以后，学生没有急着走。他在本子上写了几行字，笑着说，原来春天可以先长在一个句子里。'],
        ['新叶长到第三片的时候，温禾找到了母亲以前的订花本。里面记的不是花价，而是谁家有人生日、谁家每月需要一小束白花。','她按着本子上的地址走了一圈，有人已经搬走，有人惊讶地认出她，还有人握着她的手，说等这家花店重新开门，等了很久。','回程时，她没有觉得过去太重。那些被认真记下的旧事，也可以成为今天继续生活的理由。'],
        ['第一车鲜花抵达的清晨，整条街都还没有完全醒来。温禾一桶一桶搬进店里，鞋尖沾着水，手心被枝条划出很细的红痕。','老太太下来帮忙，学生在门口替她写新的小黑板。字还不够整齐，却比她自己写的更有生气。','太阳升起来时，她终于挂好招牌。春天来得迟了一点，但这一次，她愿意慢慢等，也愿意好好迎接。']
      ],
      6:[
        null,
        ['山下的邮包迟到了四天。顾远拆开时，里面有一双新手套、两罐茶叶，和一封写了许多天气的家信。','家里没有问他什么时候回来，只说阳台的花开了，楼下新开一家面馆，父亲终于学会给照片调亮。','他将信读了两遍，收进贴身的口袋。窗外，风仍然很大，但屋里忽然有了另一种温度。'],
        ['黎明前的风向总要测两次。顾远穿过积雪，沿着每天同样的脚印走到仪器旁，发现一只鸟停在护栏里侧。','它没有立刻飞走，只将头缩进羽毛。顾远绕远了一点，轻轻完成记录，又把门廊里的一只木箱挪到背风处。','当天的观测表上，他在备注栏写了一行：有一位很小的访客，等风停。'],
        ['炉火烧得正旺，旧钢笔却彻底写不出了。顾远拆开笔胆，在温水里泡了很久，看见一缕深蓝色慢慢散开。','这支笔是老师送的。那时他第一次去远地工作，老师说，仪器记下数据，人还得替自己记下一点别的。','他将笔重新装好，写下今天雪里的鸟、邮包里的手套，以及一个人吃完晚饭后，没有觉得孤单的片刻。'],
        ['无线电突然恢复清晰时，山下正在过节。值班员把话筒移向窗外，让顾远听了一小段街上的热闹。','有人在笑，有人在催孩子回家吃饭，远处不知哪家的锅盖落在地上。顾远隔着耳机听，竟也跟着笑起来。','轮到他回答，他打开门，让高处的风吹进话筒。两边的人安静片刻，随后都说，这声音很好。'],
        ['雪峰显出完整轮廓的那天，顾远为观测站拍了一张照片。他没有站在镜头里，只让门前那盏灯亮着。','春天已经开始从山脚向上走。积雪每天少一点，护栏里的鸟也离开了，只在木箱边留下一枚很小的羽毛。','他把羽毛夹进记录本，开始收拾回家的行李。山不会因为有人离开而变得空，但人会因为来过这里，慢慢变得宽阔。']
      ],
      7:[
        null,
        ['女孩将那张纸推近了一些，说这是外公夹在日记里的句子。外公已经记不清书名，却总在傍晚反复念起它。','许知南从柜台下取出放大镜，慢慢读完晕开的最后一行。他没有马上去找书，先给女孩倒了一杯温水。','有些书需要先找到人，才会愿意重新被翻开。那一天，他隐约觉得，书店又多了一件应该认真做的事。'],
        ['蓝色印章是书店开门第一年刻的。那时候许知南觉得，每一本从这里离开的书，都该带着一个能让人记得归路的记号。','女孩的外公就是第一位客人。他没有挑最有名的书，而是买走一本讲城里小河的散文，说作者写的那条路，自己小时候走过。','许知南找出旧账本。纸页已经发黄，那个名字却仍然清清楚楚，像从来没有离开过。'],
        ['最里面的书架很少挪动。许知南踩上矮凳，取下被几本厚书遮住的一册，封面角上正好印着那枚蓝章。','书里夹着一张公交票，票背有人写：下次带她一起来。女孩看见那行字，忽然握紧了杯子。','许知南没有问“她”是谁。他将公交票放回原处，把书轻轻合上，像替一个尚未说完的故事留好位置。'],
        ['周四，女孩推着外公来到书店。老人看见窗边的绿灯罩，原本混浊的目光慢慢停住，伸手摸了摸桌沿。','他们没有马上读书，只坐着听街上的声音。后来，老人忽然说起从前那条河，和总在桥头等他放学的人。','许知南在柜台后收拾旧纸，动作放得很轻。有些记忆需要很长时间，才能重新找到可以停靠的岸。'],
        ['拆迁通知贴上巷口那天，书店里坐满了人。有人带来旧照片，有人带来年轻时在这里买的书，还有人只带来一个一直想说的故事。','许知南拿出一本空白册子，请每个人写一页。他不再着急为书店寻找下一块招牌，先把眼前这些声音认真收好。','最后一页留给了女孩。她写：一家书店走过的路，不只在街上，也在许多人的心里。窗边的灯亮着，直到巷子里最后一个人回家。']
      ]
    };
    const defaultState = {theme:'light',filter:'all',layout:'grid',sort:'recent',lastBook:1,shelf:[1,2,3,4,5,6,7],bookState:{},sources:sourceTemplates.map(source=>structuredClone(source)),settings:{size:20,line:1.95,font:'serif',paper:'white',hand:'left'},bookmarks:{},agentMode:'off',assistant:{sessions:[],selectedByWorkspace:{source:null,reader:null},sourceEnterToSend:true,modelProfiles:[],activeId:null,demoKeyConfigured:false}};
    let saved = {};
    try { saved = JSON.parse(localStorage.getItem(storageKey) || '{}') || {}; } catch (_) {}
    let state = {...defaultState,...saved,settings:{...defaultState.settings,...saved.settings}};
    if (!['light','dark'].includes(state.theme)) state.theme='light';
    if (!['all','reading','finished'].includes(state.filter)) state.filter='all';
    if (!['grid','list'].includes(state.layout)) state.layout='grid';
    if (!Array.isArray(state.sources)) state.sources=structuredClone(defaultState.sources);
    const imagePreviewSource=state.sources.find(source=>source.id==='slow'&&source.local);
    if(imagePreviewSource&&!imagePreviewSource.inventory.includes(imagePreviewBook.id)) {
      imagePreviewSource.inventory.push(imagePreviewBook.id);
      imagePreviewSource.sections[0].entries.push({id:'image',title:'图像短篇',ids:[imagePreviewBook.id]});
    }
    if (!Array.isArray(state.shelf)) state.shelf=[1,2,3,4,5,6,7];
    state.shelf=[...new Set([1,2,3,4,5,6,7,...state.shelf.map(Number)])].filter(id=>books.some(book=>book.id===id));
    if (!state.bookState || typeof state.bookState!=='object') state.bookState={};
    if (!state.bookmarks || typeof state.bookmarks!=='object') state.bookmarks={};
    state.settings.size=Math.max(16,Math.min(30,Number(state.settings.size)||20));
    state.settings.line=Math.max(1.4,Math.min(2.4,Number(state.settings.line)||1.95));
    // 侧边栏手别偏好：旧存储缺省或非法值一律回退左手（U-05：默认左手，仅手动切换）。
    if (!['left','right'].includes(state.settings.hand)) state.settings.hand='left';
    let currentView='shelf', currentBook=books[0], currentChapter=11, catalogueTab='chapters', toastTimer, readerOrigin, progressTimer, suppressProgress=false, readerMoved=false;
    // Source-name filtering, global book search and shelf lookup keep independent state.
    // 发现书源按需加载：首次进入全部收起、不预选书源/分类；分类解析状态见 03-discover.js 的 discoverCategoryStates（仅内存）。
    const discovery={name:'',group:'all',expanded:new Set(),source:'',entry:'',mode:'catalog',facet:'all',option:'all',page:1,catalogScroll:0};
    const search={query:'',scope:'all',page:1,submitted:false};
    const manager={name:'',group:'all'};
    const viewScroll={};
    let detailContext=null,trialSession=null,readerReturn=null,pendingImport=null,exitPending=false;
    // 第二轮改稿：书源规则检查 / 规则调试 / 离线回放的会话态。不进 state、不走 save()、不写 localStorage。
    let sourceRuleSnapshots = Object.create(null);
    let sourceRuleSession = null;
    let sourceCheckStats = Object.create(null);
    let sourceImportRead = Object.create(null);
    let sourceReplayScenario = null;
    const save = () => { try { localStorage.setItem(storageKey,JSON.stringify(state)); } catch (_) {} };
    // 侧边栏手别偏好的读写：setHand 只写 state 与 localStorage；DOM 属性同步交给 02-nav.js 的 applySidebarHand()。
    const getHand = () => state.settings.hand === 'right' ? 'right' : 'left';
    const setHand = hand => { const next = hand === 'right' ? 'right' : 'left'; if (state.settings.hand === next) return next; state.settings.hand = next; save(); return next; };
    const inShelf = book => state.shelf.includes(Number(typeof book==='object'?book.id:book));
    const shelfBooks = () => books.filter(book=>inShelf(book));
    const sourceById = id => state.sources.find(source=>source.id===id);
    // 书源能力按书源自身配置判定：规则字段非空，或本地示例源声明的能力。
    function sourceHasSearchCapability(source) {
      if (!source || typeof source !== 'object') return false;
      if (String(source.searchUrl ?? '').trim()) return true;
      if (source.ruleSearch && typeof source.ruleSearch === 'object' && String(source.ruleSearch.bookList ?? '').trim()) return true;
      return source.local === true && source.searchCapable === true;
    }
    function sourceHasDiscoverCapability(source) {
      if (!source || typeof source !== 'object') return false;
      if (String(source.exploreUrl ?? '').trim()) return true;
      if (source.ruleExplore && typeof source.ruleExplore === 'object' && String(source.ruleExplore.bookList ?? '').trim()) return true;
      if (Array.isArray(source.sections) && source.sections.some(section => Array.isArray(section?.entries) && section.entries.length)) return true;
      return source.local === true && source.discoverCapable === true;
    }
    function sourceCapabilityNote(source, kind) {
      if (kind === 'discover') return sourceHasDiscoverCapability(source) ? '' : '未配置发现';
      return sourceHasSearchCapability(source) ? '' : '未配置搜索';
    }
    // 全局 enabled===false 的源不进入发现 / 搜书 / 候选；searchEnabled / discoverEnabled 仍保留各自参与开关的原值语义。
    const discoverSources = () => state.sources.filter(source=>source.enabled!==false&&source.discoverEnabled&&sourceHasDiscoverCapability(source));
    const searchSources = () => state.sources.filter(source=>source.enabled!==false&&source.searchEnabled&&sourceHasSearchCapability(source));
    const bookState = book => {const info={progress:book.progress,chapter:book.chapter,sourceId:book.id<=7?'original':null,...state.bookState[book.id],...(trialSession?.id===book.id?trialSession.info:{})};info.chapter=Math.max(0,Math.min(readingChapters(book)-1,Number(info.chapter)||0));return info;};
    // An unshelved book stays in memory until addBook commits its source and reading position.
    const rememberBook = (book, changes) => {if(!inShelf(book)){if(!trialSession||trialSession.id!==book.id)trialSession={id:book.id,info:{progress:0,chapter:0,sourceId:detailContext?.sourceId||null},bookmarks:[]};trialSession.info={...bookState(book),...changes};return;}state.bookState[book.id]={...bookState(book),...changes};save();};
    const sourceLabel = id => id==='original'?'墨读原创书库':sourceById(id)?.name||'本地示例书源';
    const candidateSources = book => state.sources.filter(source=>source.enabled!==false&&source.local&&source.inventory?.includes(book.id));
    const getEntry = (source,id) => source?.sections?.flatMap(section=>section.entries||[]).find(entry=>entry.id===id);
    const coverHTML = (book,cls='') => book.art?`<span class="cover ${cls}"><img src="${book.art}" alt="《${escapeHTML(book.title)}》书封" width="300" height="430" draggable="false"></span>`:`<span class="cover type-cover ${cls}" style="--cover-bg:${book.coverBg};--cover-ink:${book.coverInk}"><span class="cover-imprint">墨读 · 小集</span><svg class="cover-ornament" viewBox="0 0 160 220" aria-hidden="true"><path d="M0 172C44 112 82 189 160 112M0 191C59 126 107 204 160 146M19 70V34h121v36M80 28v30"/><circle cx="80" cy="108" r="37"/><path d="M57 119c19-32 30-36 48-19M70 140c-3-40 8-50 19-65"/></svg><span class="type-title">${escapeHTML(book.title)}</span><span class="type-author">${escapeHTML(book.author)} 著</span></span>`;
    function groupOptions(sources,value='all'){return `<option value="all">全部分组</option>`+[...new Set(sources.map(source=>source.group).filter(Boolean))].map(group=>`<option value="${escapeHTML(group)}" ${value===group?'selected':''}>${escapeHTML(group)}</option>`).join('');}

    // ===== 新增数据层接口（状态文案 / 连接六态 / 图片阅读 / 书源菜单与编辑器 / 发现追加 / 搜书合并 / 详情字段 / 样例数据） =====

    // A. 加载 / 失败 / 空态文案。empty.shelf 复用 discovery.html #shelf-empty 的静态文案，empty.shelfFilter 复用 #shelf-filter-empty，empty.discover 复用 03-discover.js「这一格，暂时留白」。
    const stateCopy = {
      loading: {
        region: '加载中…',
        detailInline: '目录: 加载中…',
        imageReader: '加载数据中...',
      },
      empty: {
        shelf: '下一段故事，等你开始',
        shelfFilter: '当前筛选没有书籍',
        discover: '这一格，暂时留白',
        imageReader: '本卷暂无可读图片',
        noIntro: '暂无简介',
      },
      error: {
        region: '加载失败',
        regionRetry: '重试',
        regionCacheNote: '显示的是上次缓存的内容。',
        imageReader: '图片加载失败',
        importFormat: '文件格式无法识别，请选择书源 JSON 或 TXT 文件。',
        importNetwork: '网络连接失败，请检查网络后重试。',
        importFile: '无法读取所选文件，请确认文件存在且可读取。',
      },
    };

    // B. Agent 接入六态、两个本地服务与固定演示说明。
    const connectionStates = ['未连接', '连接中', '已连接', '降级', '断开重连中', '连接失败'];
    const connectionServices = [
      { id: 'mcp',   label: 'MCP',          address: '127.0.0.1:1236/mcp' },
      { id: 'debug', label: '调试 WebSocket', address: '127.0.0.1:1235' },
    ];
    const connectionDemoNote = '设计示意 · 未实际连接';

    // C. 图片阅读器状态与页脚文案。brightness 40–100，zoom 1–3（步长 0.25）。
    const imageReaderState = {
      brightness: 100,
      zoom: 1,
      fit: true,
      volumeIndex: 0,
      volumeCount: 1,
      pageIndex: 0,
      pageCount: 1,
      bookmarked: false,
      toolbarVisible: false,
    };
    // 返回 { volume, progress }：volume 为卷标签（缺省「第1卷」），progress 为「当前页/总页 百分比」（百分比保留一位小数，总页未知为 0 时用 ~ 前缀表示，如「1/~1 0.0%」）。
    function formatImagePageIndicator(volumeLabel, pageIndex, pageCount) {
      const count = Math.max(0, Math.floor(Number(pageCount) || 0));
      const index = count ? Math.max(0, Math.min(count - 1, Math.floor(Number(pageIndex) || 0))) : 0;
      const percent = count ? (((index + 1) / count) * 100).toFixed(1) : '0.0';
      const total = count > 0 ? count : `~${index + 1}`;
      return { volume: String(volumeLabel ?? '') || '第1卷', progress: `${index + 1}/${total} ${percent}%` };
    }

    // D. 书源菜单状态。
    const sourceMenuState = { open: false, sourceId: null, pinned: false };

    // E. 发现页滚动追加状态与判定（sentinel 距视口底 160px 内触发追加）。
    const discoverFeedState = { shown: 0, total: 0, loading: false, exhausted: false, pageSize: 3 };
    function formatDiscoverCount(shown, total, exhausted) {
      const totalCount = Math.max(0, Math.floor(Number(total) || 0));
      if (exhausted) return `已显示全部 ${totalCount} 本`;
      const shownCount = Math.max(0, Math.min(totalCount, Math.floor(Number(shown) || 0)));
      return `已显示 ${shownCount} / ${totalCount} 本`;
    }
    function shouldLoadMore(sentinelRect, viewportHeight) {
      if (!sentinelRect) return false;
      return sentinelRect.top <= (Number(viewportHeight) || 0) + 160;
    }

    // F. 搜书合并去重：合并键为「书名 + 作者」，同书不同源合并为一条并保留 sources（源 ID，去重）。结果不带书源名字段，搜索页不显示当前书源名。
    function mergeSearchResults(rawResults) {
      const merged = new Map();
      (Array.isArray(rawResults) ? rawResults : []).forEach(item => {
        if (!item) return;
        const book = item.book || item;
        const key = `${String(book.title ?? '').trim()}\u0000${String(book.author ?? '').trim()}`;
        if (!merged.has(key)) merged.set(key, { book, sources: [] });
        const entry = merged.get(key);
        const sourceId = item.sourceId ?? book.sourceId;
        if (sourceId && !entry.sources.includes(sourceId)) entry.sources.push(sourceId);
      });
      return [...merged.values()];
    }

    // G. 详情页字段：空字段不隐藏（只提供判空，不提供隐藏空字段的函数）。
    const detailFields = [
      { key: 'author',    label: '作者', value: '林屿' },
      { key: 'source',    label: '来源', value: '墨读原创书库' },
      { key: 'latest',    label: '最新', value: '第32章 所有来信，终会抵达' },
      { key: 'group',     label: '分组', value: '' },
      { key: 'catalogue', label: '目录', value: '共 32 章' },
    ];
    function isDetailFieldEmpty(field) {
      return !field || !String(field.value ?? '').trim();
    }

    // H. 样例数据补充（不改动已有样例字段）。图片书多卷：卷名 + 每卷页数组（页数 3 / 2 / 4，第 1 卷第 1 页与 imagePage 一致）。
    // 注意：volumes[].pages[] 是图片阅读器（08-reader-image.js）的「卷 + 横向页数组」；
    // 数据契约里的章节 blocks[] 是纵向图文流（有序文字块 / 图片块），两者结构不同，不要混用（图库漫画样例见文件末尾）。
    imagePreviewBook.volumes = [
      { name: '第1卷', pages: ['art/03.svg', 'art/04.svg', 'art/05.svg'] },
      { name: '第2卷', pages: ['art/06.svg', 'art/07.svg'] },
      { name: '第3卷', pages: ['art/08.svg', 'art/09.svg', 'art/10.svg', 'art/11.svg'] },
    ];
    // 书源列表样例：type / bookSourceType 0=文本、2=图片；lamp 置顶、old 禁用、slow 为图片类型；tuku 为图库漫画离线样例源。
    const sourceListSamples = [
      { id: 'lamp', name: '琅灯书房', group: '文学', enabled: true,  pinned: true,  type: 0, bookSourceType: 0 },
      { id: 'pine', name: '松风文库', group: '江湖', enabled: true,  pinned: false, type: 0, bookSourceType: 0 },
      { id: 'slow', name: '慢页茶屋', group: '日常', enabled: true,  pinned: false, type: 2, bookSourceType: 2 },
      { id: 'star', name: '星舟档案', group: '幻想', enabled: true,  pinned: false, type: 0, bookSourceType: 0 },
      { id: 'old',  name: '旧渡藏书', group: '文学', enabled: false, pinned: false, type: 0, bookSourceType: 0 },
      { id: 'tuku', name: '图库漫画', group: '漫画', enabled: true,  pinned: false, type: 2, bookSourceType: 2 },
    ];
    // 发现页分类入口样例：6 个，一行 3 个排布；icon 取自 discovery.html 内联 sprite。
    const discoverCategories = [
      { id: 'harbor',  label: '海港与悬疑', icon: 'compass' },
      { id: 'ancient', label: '古风奇谭',   icon: 'flower' },
      { id: 'journey', label: '山野行记',   icon: 'shelf' },
      { id: 'orbit',   label: '科幻远行',   icon: 'spark' },
      { id: 'daily',   label: '温暖日常',   icon: 'sun' },
      { id: 'city',    label: '城市故事',   icon: 'source' },
    ];
    // 搜书原始结果样例：8 条，合并后 4 条（潮汐档案 3 源、槐里茶铺 2 源、雨停在岛上 2 源、失重花园 1 源）。
    const rawSearchResults = [
      { book: books.find(book => book.id === 8),  sourceId: 'lamp' },
      { book: books.find(book => book.id === 8),  sourceId: 'paper' },
      { book: books.find(book => book.id === 8),  sourceId: 'old' },
      { book: books.find(book => book.id === 11), sourceId: 'lamp' },
      { book: books.find(book => book.id === 11), sourceId: 'paper' },
      { book: books.find(book => book.id === 12), sourceId: 'lamp' },
      { book: books.find(book => book.id === 12), sourceId: 'slow' },
      { book: books.find(book => book.id === 10), sourceId: 'star' },
    ];

    // ===== 图库漫画离线样例（数据契约第一轮改版，与 fixtures/04-tuku-comic.json 同源）=====
    // 站点 https://www.tuku.cc/：bookSourceType 2（图片类）样例源，与 sourceTemplates 中的文本源（bookSourceType 0）并列，供后续按类型分流。
    // 离线回放约定：标记 TUKU-OFFLINE-SAMPLE-v1 + 专用路径 /offline-sample/；普通同址导入不会自动获得样例书目。
    // 130 组合 = 2 状态 × 5 地区 × 13 题材：由维度表生成发现条目与结果键，分类结果只存 bookId（引用 tukuComicBooks 池），不是 130 份重复数据。
    // 与 imagePreviewBook.volumes[].pages[] 的关系：volumes 是 08-reader-image.js 使用的「卷 + 横向页数组」；
    // 本样例的章节 blocks[] 是纵向图文流（有序文字块 / 图片块），二者结构不同，不要混用。
    const TUKU_OFFLINE_MARKER = 'TUKU-OFFLINE-SAMPLE-v1';
    const TUKU_REPLAY_PREFIX = '/offline-sample/';
    const TUKU_IMAGE_REFERER = 'https://www.tuku.cc/';
    const TUKU_TARGET_NAME = '和青梅竹马之间不会有恋爱喜剧';
    const TUKU_TARGET_BOOK_ID = 'tk-g02-1';
    const TUKU_SELECTOR_S0 = 'class.content@tag.img@data-original';
    const TUKU_SELECTOR_S11 = 'class.comic-contain@html##<amp-img.*src="##<amp-img src="';
    const TUKU_SELECTOR_S8 = "java.getElements('.chaptercontent div img').attr('src')";
    const TUKU_SELECTOR_S1 = 'JSON.parse(result).data.pages.docs[].media.path';
    const TUKU_SELECTOR_S4 = 'data.data.image_list[].toDataUrl';
    const tukuComicDimensions = {
      statuses: [
        { id: 'status1', status: 1, label: '连载中' },
        { id: 'status2', status: 2, label: '已完结' },
      ],
      regions: [
        { id: 'region1', region: 1, label: '港台' },
        { id: 'region2', region: 2, label: '日本' },
        { id: 'region3', region: 3, label: '韩国' },
        { id: 'region4', region: 4, label: '大陆' },
        { id: 'region5', region: 5, label: '欧美' },
      ],
      genres: [
        { id: 'tag1', tag: 1, label: '热血' },
        { id: 'tag2', tag: 2, label: '恋爱' },
        { id: 'tag4', tag: 4, label: '百合' },
        { id: 'tag5', tag: 5, label: '彩虹' },
        { id: 'tag6', tag: 6, label: '冒险' },
        { id: 'tag9', tag: 9, label: '后宫' },
        { id: 'tag10', tag: 10, label: '治愈' },
        { id: 'tag16', tag: 16, label: '悬疑' },
        { id: 'tag18', tag: 18, label: '搞笑' },
        { id: 'tag19', tag: 19, label: '奇幻' },
        { id: 'tag24', tag: 24, label: '历史' },
        { id: 'tag31', tag: 31, label: '古风' },
        { id: 'tag33', tag: 33, label: '都市' },
      ],
    };
    // 发现条目契约：{ title, url, style: { layout_flexBasisPercent, layout_flexGrow } }；url 含 {{page}}。
    // 结构与真实 S0 exploreUrl 的 132 条一致（2 个状态标题 + 130 个组合），S0 原文以 JSON 字符串保存在 tukuComicSource.exploreUrl。
    const tukuComicExploreEntries = (() => {
      const entries = [];
      tukuComicDimensions.statuses.forEach(status => {
        entries.push({ title: status.label, url: '', style: { layout_flexBasisPercent: 1, layout_flexGrow: 1 } });
        tukuComicDimensions.regions.forEach(region => {
          tukuComicDimensions.genres.forEach(genre => {
            entries.push({
              title: `${genre.label}-${region.label}`,
              url: `/comics-region${region.region}-tag${genre.tag}-status${status.status}-p{{page}}/`,
              style: { layout_flexBasisPercent: 0.25, layout_flexGrow: 1 },
            });
          });
        });
      });
      return entries;
    })();
    // 书目池：13 题材 × 6 本 = 78（含搜索命中的完整书名《和青梅竹马之间不会有恋爱喜剧》= tk-g02-1）。
    // 结果契约：{ name, coverUrl, bookUrl }；池内额外带 id 供分类结果按 bookId 引用。
    const tukuComicBooks = (() => {
      const pool = [];
      const nums = ['一', '二', '三', '四', '五', '六'];
      tukuComicDimensions.genres.forEach((genre, gi) => {
        for (let n = 1; n <= 6; n += 1) {
          const id = `tk-g${String(gi + 1).padStart(2, '0')}-${n}`;
          const k = gi * 6 + (n - 1);
          pool.push({
            id,
            name: gi === 1 && n === 1 ? TUKU_TARGET_NAME : `${genre.label}短篇 ${nums[n - 1]}`,
            coverUrl: `art/${String(3 + (k % 9)).padStart(2, '0')}.svg`,
            bookUrl: `${TUKU_REPLAY_PREFIX}comic/${id}/`,
          });
        }
      });
      return pool;
    })();
    const tukuComicBookById = id => tukuComicBooks.find(book => book.id === id);
    const tukuComicBookResult = book => ({ name: book.name, coverUrl: book.coverUrl, bookUrl: book.bookUrl });
    // 分类结果：键 region{R}-tag{T}-status{S} 对应 explore 条目 url；每分类两页、每页 3 本、两页不重叠（只存 bookId）。
    const tukuComicCategoryResults = (() => {
      const map = {};
      tukuComicDimensions.statuses.forEach((status, si) => {
        tukuComicDimensions.regions.forEach((region, ri) => {
          tukuComicDimensions.genres.forEach((genre, gi) => {
            const shift = (ri + si) % 6;
            const genreBooks = tukuComicBooks.slice(gi * 6, gi * 6 + 6);
            const pick = offset => [0, 1, 2].map(i => genreBooks[(offset + i) % 6].id);
            map[`region${region.region}-tag${genre.tag}-status${status.status}`] = { page1: pick(shift), page2: pick(shift + 3) };
          });
        });
      });
      return map;
    })();
    const tukuComicResultsFor = (categoryKey, page) => {
      const entry = tukuComicCategoryResults[categoryKey];
      const ids = entry ? entry[page === 2 ? 'page2' : 'page1'] : [];
      return ids.map(tukuComicBookById).filter(Boolean).map(tukuComicBookResult);
    };
    // 搜索用例：完整书名命中 checkKeyWord；另备未知词与 checkKeyWord 不匹配词，均返回 0 结果。
    const tukuComicSearchCases = [
      { id: 'hit', query: TUKU_TARGET_NAME, match: 'checkKeyWord-hit', results: [tukuComicBookResult(tukuComicBookById(TUKU_TARGET_BOOK_ID))] },
      { id: 'unknown', query: '不存在的漫画', match: 'no-result', results: [] },
      { id: 'keyword-mismatch', query: '潮汐档案', match: 'checkKeyWord-miss', reason: '查询词不包含 ruleSearch.checkKeyWord「和青梅竹马之间不会有恋爱喜剧」，按 checkKeyWord 不命中处理', results: [] },
    ];
    // 章节契约：{ title, chapterUrl, blocks[] }；图片块带 src 与来源形态 source（dom-html / attr-js / api-json），并标明 Referer 需求。
    const tukuComicTextBlock = text => ({ type: 'text', text });
    const tukuComicImageBlock = (src, source, extra) => Object.assign({ type: 'image', src, source, referer: TUKU_IMAGE_REFERER }, extra || {});
    const tukuComicChapter = (index, title, blocks) => ({ title, chapterUrl: `${TUKU_REPLAY_PREFIX}comic/${TUKU_TARGET_BOOK_ID}/chapter-${index}/`, blocks });
    // 详情与阅读器共用同一份完整章节数组 tukuComicChapters（12 话；首话 6 图、第 2 话 3 图，足以演示首章/末章/键盘打开）。
    const tukuComicChapters = [
      tukuComicChapter(1, '第1话 一起长大的早晨', [
        tukuComicTextBlock('（演示旁白）青梅竹马的早晨，总是从同一班电车开始。'),
        tukuComicImageBlock('art/03.svg', 'dom-html', { selector: 'img@html', sample: 'S3' }),
        tukuComicImageBlock('art/04.svg', 'attr-js', { selector: TUKU_SELECTOR_S0, sample: 'S0' }),
        tukuComicImageBlock('art/05.svg', 'api-json', { selector: TUKU_SELECTOR_S1, sample: 'S1' }),
        tukuComicImageBlock('art/06.svg', 'api-json', { selector: TUKU_SELECTOR_S4, sample: 'S4', encoding: 'base64-data-url', note: '演示：回放 src 使用本地素材；真实形态为 JS 生成的 data:image/...;base64 URL' }),
        tukuComicImageBlock('art/07.svg', 'attr-js', { selector: TUKU_SELECTOR_S8, sample: 'S8' }),
        tukuComicImageBlock('art/08.svg', 'attr-js', { selector: TUKU_SELECTOR_S0, sample: 'S0' }),
      ]),
      tukuComicChapter(2, '第2话 邻座的约定', [
        tukuComicImageBlock('art/09.svg', 'dom-html', { selector: TUKU_SELECTOR_S11, sample: 'S11' }),
        tukuComicImageBlock('art/10.svg', 'attr-js', { selector: TUKU_SELECTOR_S0, sample: 'S0' }),
        tukuComicImageBlock('art/11.svg', 'api-json', { selector: TUKU_SELECTOR_S1, sample: 'S1' }),
      ]),
      tukuComicChapter(3, '第3话 便当与心跳', [
        tukuComicTextBlock('（演示）这一话开始进入日常篇。'),
        tukuComicImageBlock('art/03.svg', 'attr-js', { selector: TUKU_SELECTOR_S0, sample: 'S0' }),
      ]),
      tukuComicChapter(4, '第4话 文化祭前夜', [
        tukuComicImageBlock('art/04.svg', 'api-json', { selector: TUKU_SELECTOR_S1, sample: 'S1' }),
      ]),
      tukuComicChapter(5, '第5话 雨天的伞', [
        tukuComicTextBlock('（演示）雨天的伞下，两人谁也没有先开口。'),
        tukuComicImageBlock('art/05.svg', 'dom-html', { selector: 'img@html', sample: 'S3' }),
      ]),
      tukuComicChapter(6, '第6话 被误会的关系', [
        tukuComicImageBlock('art/06.svg', 'attr-js', { selector: TUKU_SELECTOR_S0, sample: 'S0' }),
      ]),
      tukuComicChapter(7, '第7话 社团合宿', [
        tukuComicTextBlock('（演示）社团合宿的夜晚，灯火比平时更亮。'),
        tukuComicImageBlock('art/07.svg', 'api-json', { selector: TUKU_SELECTOR_S1, sample: 'S1' }),
      ]),
      tukuComicChapter(8, '第8话 补习的夜晚', [
        tukuComicImageBlock('art/08.svg', 'dom-html', { selector: TUKU_SELECTOR_S11, sample: 'S11' }),
      ]),
      tukuComicChapter(9, '第9话 初恋的传闻', [
        tukuComicTextBlock('（演示）关于初恋的传闻，在教室里悄悄传开。'),
        tukuComicImageBlock('art/09.svg', 'attr-js', { selector: TUKU_SELECTOR_S0, sample: 'S0' }),
      ]),
      tukuComicChapter(10, '第10话 夏日的烟花', [
        tukuComicImageBlock('art/10.svg', 'api-json', { selector: TUKU_SELECTOR_S1, sample: 'S1' }),
      ]),
      tukuComicChapter(11, '第11话 说不出口的话', [
        tukuComicTextBlock('（演示）有些话，始终没能说出口。'),
        tukuComicImageBlock('art/11.svg', 'dom-html', { selector: 'img@html', sample: 'S3' }),
      ]),
      tukuComicChapter(12, '第12话 恋人未满', [
        tukuComicImageBlock('art/03.svg', 'attr-js', { selector: TUKU_SELECTOR_S0, sample: 'S0' }),
      ]),
    ];
    // 详情契约：{ name, author, intro, status, chapters[] }；status 为独立字段（'连载中' | '已完结'），不是 tag。
    const tukuComicDetail = {
      name: TUKU_TARGET_NAME,
      author: '青叶遥（演示）',
      intro: '从小一起长大的邻家两人，升入同一所高中后，被分到了相邻的座位。明明只是熟悉得不能再熟悉的青梅竹马，周围人却总爱起哄。两人一边维持着「只是朋友」的默契，一边在日常里慢慢发现彼此的心意……（演示简介）',
      status: '连载中',
      chapters: tukuComicChapters,
    };
    // 状态测试变体：空章 / 图片加载失败（src 故意指向不存在的素材）。
    const tukuComicChapterVariants = {
      emptyChapter: tukuComicChapter(13, '第13话 休刊号（空章·演示）', []),
      brokenImageChapter: tukuComicChapter(14, '第14话 图源失效（演示）', [
        tukuComicTextBlock('（演示）下面的图片块刻意指向不存在的素材，用于验证图片加载失败状态。'),
        tukuComicImageBlock('art/99-missing.svg', 'attr-js', { selector: TUKU_SELECTOR_S0, sample: 'S0', intendedError: true, note: '演示：素材路径故意不存在，触发图片加载失败状态' }),
        tukuComicImageBlock('art/04.svg', 'attr-js', { selector: TUKU_SELECTOR_S0, sample: 'S0' }),
      ]),
    };
    // 布局权重三种情况：四项各占 25% / 有剩余空间按不同权重分配 / 无权重自由换行。
    const tukuComicLayoutCases = [
      { id: 'equal-quarter', label: '四项各占 25%', entry: { title: '热血-港台', url: '/comics-region1-tag1-status1-p{{page}}/', style: { layout_flexBasisPercent: 0.25, layout_flexGrow: 1 } }, note: 'S0 全部 130 个组合条目均为该形态（真实 exploreUrl 原文）；两个状态标题条目为 layout_flexBasisPercent:1、layout_flexGrow:1。' },
      { id: 'grow-weight', label: '有剩余空间时按不同权重分配', entry: { title: '编辑推荐', url: `${TUKU_REPLAY_PREFIX}discover/weighted-p{{page}}/`, style: { layout_flexBasisPercent: 0.15, layout_flexGrow: 2 } }, note: '演示条目（非 S0 原文）：不同 layout_flexGrow 在剩余空间按权重分配；真实 S0 未配置此项。' },
      { id: 'no-weight', label: '无权重时自由换行', entry: { title: '最新上架', url: `${TUKU_REPLAY_PREFIX}discover/free-p{{page}}/` }, note: '演示条目（非 S0 原文）：无 style 字段，无 layout_flexBasisPercent / layout_flexGrow，自由换行。' },
    ];
    // 图片块来源形态：A DOM 内嵌 HTML、B 属性 + @js 拼标签（S0 真实形态）、C JSON API 数组 / base64 data URL。
    const tukuComicBlockSources = [
      { source: 'dom-html', meaning: '规则在 DOM 内嵌 HTML 中取图（如 img@html，或把 amp-img 改写为 img）', sample: 'S3 / S11', selectorExample: 'img@html' },
      { source: 'attr-js', meaning: '选择器取图片属性，再用 @js 拼接 <img> 标签（S0 真实 ruleContent.content 即此形态）', sample: 'S0 / S5 / S8', selectorExample: TUKU_SELECTOR_S0 },
      { source: 'api-json', meaning: '从 JSON API 图片数组取 URL 再拼 <img>，或由 JS 生成 base64 data URL（encoding=base64-data-url）', sample: 'S1 / S2 / S4', selectorExample: TUKU_SELECTOR_S1 },
    ];
    // 图库漫画样例源：bookSourceType 2（图片 / 漫画）；字段对齐真实 S0，离线标记 + 专用路径用于关联本地回放数据。
    const tukuComicSource = {
      id: 'tuku',
      name: '图库漫画',
      group: '漫画',
      url: 'https://www.tuku.cc/',
      bookSourceType: 2,
      local: true,
      offlineSample: true,
      sampleMarker: TUKU_OFFLINE_MARKER,
      replayPathPrefix: TUKU_REPLAY_PREFIX,
      searchUrl: 'search?title={{key}}',
      checkKeyWord: TUKU_TARGET_NAME,
      exploreUrl: JSON.stringify(tukuComicExploreEntries),
      searchCapable: true,
      discoverCapable: true,
      searchEnabled: true,
      discoverEnabled: true,
      updatedAt: 1780321285166,
      inventory: [],
      sections: [],
      ruleExplore: { bookList: 'class.swiper-card-item-img', bookUrl: 'href', coverUrl: 'tag.img@data-original', name: 'title' },
      ruleSearch: { bookList: 'class.hidden@class.swiper-card-item', bookUrl: 'class.swiper-card-item-img@href', checkKeyWord: TUKU_TARGET_NAME, coverUrl: 'class.swiper-card-item-img@tag.img@src', name: 'class.swiper-card-item-img@title' },
      ruleToc: { chapterList: 'class.manga-chapter-wrap@class.manga-chapter-item', chapterName: 'class.i-b@text', chapterUrl: 'href' },
      ruleContent: {
        content: String.raw`class.content@tag.img@data-original
@js:
result = result.split("\n");
var list = '';
for (var i = 0; i < result.length; i++) {
    if (result[i] != ''){
        list += "　　<img src=\"" + result[i] + "\">\n";
    }
}
list;`,
      },
      ruleBookInfo: {},
      header: JSON.stringify({ 'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/147.0.0.0 Safari/537.36 Edg/147.0.0.0', Referer: 'https://www.tuku.cc/', DNT: '1' }),
      bookSourceComment: '【离线回放样例 TUKU-OFFLINE-SAMPLE-v1】本地回放书目/章节/正文均为演示数据，非真实抓取结果；仅带离线标记并使用 /offline-sample/ 路径的 URL 才关联离线数据。',
    };
    // 与文本源（bookSourceType: 0 的 sourceTemplates）并列，供后续按 bookSourceType 分流。
    const comicSourceTemplates = [tukuComicSource];
    // ===== 动态发现离线夹具（与 fixtures/05-dynamic-explore.json 同源，只保留匹配与回放所需字段）=====
    // 来源：shareBookSource.json「绅士漫画（动态域名版）」，exploreUrl 以 <js> 开头；原型不执行 JS，
    // exploreItems 是对 <js> 文本中 G()/B()/W() 调用的静态提取（35 项 = 9 标题 + 25 链接 + 1 按钮）；
    // sampleResults 为合成演示数据（离线演示 · 合成数据），键 = 分类 title 或 title@index（同名分类用 @index 区分）；
    // 缺键 = 该分类未收录（unrecorded），空数组 = 已收录但无结果（empty），缺 page2 键 = 未收录第 2 页。
    const DYNAMIC_EXPLORE_FIXTURE = {
      marker: "WN-DYNAMIC-EXPLORE-OFFLINE-v1",
      source: {
        bookSourceName: "绅士漫画（动态域名版）",
        bookSourceGroup: "18漫画",
        bookSourceType: 2,
        bookSourceUrl: "https://www.wn10.shop/",
        enabledExplore: true,
        exploreUrl: "<js>var U='{{source.getBookSourceUrl()}}';var k=[];function G(t){k.push({title:t,style:{layout_flexBasisPercent:1,layout_wrapBefore:true,layout_justifySelf:'flex_start'}});}function B(t,u){k.push({title:t,url:U+u,style:{layout_flexBasisPercent:0.23}});}function W(t,a){k.push({title:t,type:'button',action:a,style:{layout_flexBasisPercent:0.23}});}var C=String.fromCharCode(39);G('🆕 更新');B('最近更新','albums-index-page-{{page}}.html');B('全部','albums-index-page-{{page}}-cate-5.html');G('🔥 排行');B('日榜','albums-favorite_ranking-page-{{page}}-type-day.html');B('周榜','albums-favorite_ranking-page-{{page}}-type-week.html');B('月榜','albums-favorite_ranking-page-{{page}}-type-month.html');B('年榜','albums-favorite_ranking-page-{{page}}-type-year.html');G('🈶 汉化');B('同人誌','albums-index-page-{{page}}-cate-1.html');B('单行本','albums-index-page-{{page}}-cate-9.html');B('短篇','albums-index-page-{{page}}-cate-10.html');B('韩漫','albums-index-page-{{page}}-cate-20.html');G('🇯🇵 日语');B('同人誌','albums-index-page-{{page}}-cate-12.html');B('单行本','albums-index-page-{{page}}-cate-13.html');B('短篇','albums-index-page-{{page}}-cate-14.html');G('🇬🇧 英语');B('同人誌','albums-index-page-{{page}}-cate-16.html');B('单行本','albums-index-page-{{page}}-cate-17.html');B('短篇','albums-index-page-{{page}}-cate-18.html');G('🇰🇷 韩漫');B('全部','albums-index-page-{{page}}-cate-19.html');B('生肉','albums-index-page-{{page}}-cate-21.html');G('🎨 图集');B('CG画集','albums-index-page-{{page}}-cate-2.html');B('Cosplay','albums-index-page-{{page}}-cate-3.html');B('3D','albums-index-page-{{page}}-cate-22.html');B('AI图集','albums-index-page-{{page}}-cate-37.html');G('🏷 标签');B('全彩','albums-index-tag-%E5%85%A8%E5%BD%A9-page-{{page}}.html');B('DL版','albums-index-tag-DL%E7%89%88-page-{{page}}.html');B('韩漫','albums-index-tag-%E9%9F%93%E6%BC%AB-page-{{page}}.html');G('🛠 维护');W('清图片线路缓存','source.put('+C+'imgH'+C+','+C+C+');java.toast('+C+'已清除,重进章节将自动重测线路'+C+')');JSON.stringify(k);</js>",
      },
      exploreItems: [
        {"index":0,"type":"title","title":"🆕 更新","style":{"layout_flexBasisPercent":1,"layout_wrapBefore":true,"layout_justifySelf":"flex_start"}},
        {"index":1,"type":"link","title":"最近更新","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":2,"type":"link","title":"全部","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-5.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":3,"type":"title","title":"🔥 排行","style":{"layout_flexBasisPercent":1,"layout_wrapBefore":true,"layout_justifySelf":"flex_start"}},
        {"index":4,"type":"link","title":"日榜","url":"{{source.getBookSourceUrl()}}albums-favorite_ranking-page-{{page}}-type-day.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":5,"type":"link","title":"周榜","url":"{{source.getBookSourceUrl()}}albums-favorite_ranking-page-{{page}}-type-week.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":6,"type":"link","title":"月榜","url":"{{source.getBookSourceUrl()}}albums-favorite_ranking-page-{{page}}-type-month.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":7,"type":"link","title":"年榜","url":"{{source.getBookSourceUrl()}}albums-favorite_ranking-page-{{page}}-type-year.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":8,"type":"title","title":"🈶 汉化","style":{"layout_flexBasisPercent":1,"layout_wrapBefore":true,"layout_justifySelf":"flex_start"}},
        {"index":9,"type":"link","title":"同人誌","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-1.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":10,"type":"link","title":"单行本","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-9.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":11,"type":"link","title":"短篇","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-10.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":12,"type":"link","title":"韩漫","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-20.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":13,"type":"title","title":"🇯🇵 日语","style":{"layout_flexBasisPercent":1,"layout_wrapBefore":true,"layout_justifySelf":"flex_start"}},
        {"index":14,"type":"link","title":"同人誌","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-12.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":15,"type":"link","title":"单行本","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-13.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":16,"type":"link","title":"短篇","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-14.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":17,"type":"title","title":"🇬🇧 英语","style":{"layout_flexBasisPercent":1,"layout_wrapBefore":true,"layout_justifySelf":"flex_start"}},
        {"index":18,"type":"link","title":"同人誌","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-16.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":19,"type":"link","title":"单行本","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-17.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":20,"type":"link","title":"短篇","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-18.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":21,"type":"title","title":"🇰🇷 韩漫","style":{"layout_flexBasisPercent":1,"layout_wrapBefore":true,"layout_justifySelf":"flex_start"}},
        {"index":22,"type":"link","title":"全部","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-19.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":23,"type":"link","title":"生肉","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-21.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":24,"type":"title","title":"🎨 图集","style":{"layout_flexBasisPercent":1,"layout_wrapBefore":true,"layout_justifySelf":"flex_start"}},
        {"index":25,"type":"link","title":"CG画集","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-2.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":26,"type":"link","title":"Cosplay","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-3.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":27,"type":"link","title":"3D","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-22.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":28,"type":"link","title":"AI图集","url":"{{source.getBookSourceUrl()}}albums-index-page-{{page}}-cate-37.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":29,"type":"title","title":"🏷 标签","style":{"layout_flexBasisPercent":1,"layout_wrapBefore":true,"layout_justifySelf":"flex_start"}},
        {"index":30,"type":"link","title":"全彩","url":"{{source.getBookSourceUrl()}}albums-index-tag-%E5%85%A8%E5%BD%A9-page-{{page}}.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":31,"type":"link","title":"DL版","url":"{{source.getBookSourceUrl()}}albums-index-tag-DL%E7%89%88-page-{{page}}.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":32,"type":"link","title":"韩漫","url":"{{source.getBookSourceUrl()}}albums-index-tag-%E9%9F%93%E6%BC%AB-page-{{page}}.html","style":{"layout_flexBasisPercent":0.23}},
        {"index":33,"type":"title","title":"🛠 维护","style":{"layout_flexBasisPercent":1,"layout_wrapBefore":true,"layout_justifySelf":"flex_start"}},
        {"index":34,"type":"button","title":"清图片线路缓存","action":"source.put('imgH','');java.toast('已清除,重进章节将自动重测线路')","style":{"layout_flexBasisPercent":0.23}},
      ],
      sampleResults: {
        "最近更新": {
          page1: [
            {"id":"wn-01","title":"雾港日常 一","author":"临海（演示）","cover":"art/03.svg","url":"/offline-sample/wn/wn-01/","intro":"（离线演示 · 合成数据）雾港的清晨从一班渡船开始，码头边的小店刚刚开门。","kind":"同人誌·汉化"},
            {"id":"wn-02","title":"雾港日常 二","author":"临海（演示）","cover":"art/04.svg","url":"/offline-sample/wn/wn-02/","intro":"（离线演示 · 合成数据）雾港的午后落了一场小雨，旧钟楼的钟慢了半拍。","kind":"同人誌·汉化"},
            {"id":"wn-03","title":"夏夜列车 一","author":"夏川（演示）","cover":"art/05.svg","url":"/offline-sample/wn/wn-03/","intro":"（离线演示 · 合成数据）末班列车驶出站台，车窗外的灯一盏一盏往后退。","kind":"单行本·汉化"},
            {"id":"wn-04","title":"夏夜列车 二","author":"夏川（演示）","cover":"art/06.svg","url":"/offline-sample/wn/wn-04/","intro":"（离线演示 · 合成数据）车厢里只剩两位乘客，广播报出一个不存在的小站。","kind":"单行本·汉化"},
            {"id":"wn-05","title":"海风信箱 一","author":"汐见（演示）","cover":"art/07.svg","url":"/offline-sample/wn/wn-05/","intro":"（离线演示 · 合成数据）海边的旧信箱里躺着一封没有寄出的信。","kind":"同人誌·日语"},
            {"id":"wn-06","title":"海风信箱 二","author":"汐见（演示）","cover":"art/08.svg","url":"/offline-sample/wn/wn-06/","intro":"（离线演示 · 合成数据）信纸背面写着一个日期，正好是今天。","kind":"同人誌·日语"},
          ],
          page2: [
            {"id":"wn-07","title":"旧城书店 一","author":"叶栖（演示）","cover":"art/09.svg","url":"/offline-sample/wn/wn-07/","intro":"（离线演示 · 合成数据）旧城巷口的书店只在傍晚营业，店主记得每位常客的口味。","kind":"韩漫·汉化"},
            {"id":"wn-08","title":"旧城书店 二","author":"叶栖（演示）","cover":"art/10.svg","url":"/offline-sample/wn/wn-08/","intro":"（离线演示 · 合成数据）书架最上层的一本旧书，扉页上写着一行陌生的字。","kind":"韩漫·汉化"},
            {"id":"wn-09","title":"星图工坊 一","author":"岚（演示）","cover":"art/11.svg","url":"/offline-sample/wn/wn-09/","intro":"（离线演示 · 合成数据）工坊的天花板画满星图，每一颗都对应一段草稿。","kind":"CG画集"},
            {"id":"wn-10","title":"星图工坊 二","author":"岚（演示）","cover":"art/03.svg","url":"/offline-sample/wn/wn-10/","intro":"（离线演示 · 合成数据）新画集的第一页留白，等待下一个故事落笔。","kind":"CG画集"},
          ],
        },
        "日榜": {
          page1: [
            {"id":"wn-03","title":"夏夜列车 一","author":"夏川（演示）","cover":"art/05.svg","url":"/offline-sample/wn/wn-03/","intro":"（离线演示 · 合成数据）末班列车驶出站台，车窗外的灯一盏一盏往后退。","kind":"单行本·汉化"},
            {"id":"wn-01","title":"雾港日常 一","author":"临海（演示）","cover":"art/03.svg","url":"/offline-sample/wn/wn-01/","intro":"（离线演示 · 合成数据）雾港的清晨从一班渡船开始，码头边的小店刚刚开门。","kind":"同人誌·汉化"},
            {"id":"wn-05","title":"海风信箱 一","author":"汐见（演示）","cover":"art/07.svg","url":"/offline-sample/wn/wn-05/","intro":"（离线演示 · 合成数据）海边的旧信箱里躺着一封没有寄出的信。","kind":"同人誌·日语"},
            {"id":"wn-07","title":"旧城书店 一","author":"叶栖（演示）","cover":"art/09.svg","url":"/offline-sample/wn/wn-07/","intro":"（离线演示 · 合成数据）旧城巷口的书店只在傍晚营业，店主记得每位常客的口味。","kind":"韩漫·汉化"},
            {"id":"wn-09","title":"星图工坊 一","author":"岚（演示）","cover":"art/11.svg","url":"/offline-sample/wn/wn-09/","intro":"（离线演示 · 合成数据）工坊的天花板画满星图，每一颗都对应一段草稿。","kind":"CG画集"},
          ],
        },
        "全部@2": {
          page1: [
            {"id":"wn-01","title":"雾港日常 一","author":"临海（演示）","cover":"art/03.svg","url":"/offline-sample/wn/wn-01/","intro":"（离线演示 · 合成数据）雾港的清晨从一班渡船开始，码头边的小店刚刚开门。","kind":"同人誌·汉化"},
            {"id":"wn-02","title":"雾港日常 二","author":"临海（演示）","cover":"art/04.svg","url":"/offline-sample/wn/wn-02/","intro":"（离线演示 · 合成数据）雾港的午后落了一场小雨，旧钟楼的钟慢了半拍。","kind":"同人誌·汉化"},
            {"id":"wn-03","title":"夏夜列车 一","author":"夏川（演示）","cover":"art/05.svg","url":"/offline-sample/wn/wn-03/","intro":"（离线演示 · 合成数据）末班列车驶出站台，车窗外的灯一盏一盏往后退。","kind":"单行本·汉化"},
            {"id":"wn-04","title":"夏夜列车 二","author":"夏川（演示）","cover":"art/06.svg","url":"/offline-sample/wn/wn-04/","intro":"（离线演示 · 合成数据）车厢里只剩两位乘客，广播报出一个不存在的小站。","kind":"单行本·汉化"},
            {"id":"wn-05","title":"海风信箱 一","author":"汐见（演示）","cover":"art/07.svg","url":"/offline-sample/wn/wn-05/","intro":"（离线演示 · 合成数据）海边的旧信箱里躺着一封没有寄出的信。","kind":"同人誌·日语"},
            {"id":"wn-06","title":"海风信箱 二","author":"汐见（演示）","cover":"art/08.svg","url":"/offline-sample/wn/wn-06/","intro":"（离线演示 · 合成数据）信纸背面写着一个日期，正好是今天。","kind":"同人誌·日语"},
          ],
        },
        "全部@22": {
          page1: [
            {"id":"wn-01","title":"雾港日常 一","author":"临海（演示）","cover":"art/03.svg","url":"/offline-sample/wn/wn-01/","intro":"（离线演示 · 合成数据）雾港的清晨从一班渡船开始，码头边的小店刚刚开门。","kind":"同人誌·汉化"},
            {"id":"wn-02","title":"雾港日常 二","author":"临海（演示）","cover":"art/04.svg","url":"/offline-sample/wn/wn-02/","intro":"（离线演示 · 合成数据）雾港的午后落了一场小雨，旧钟楼的钟慢了半拍。","kind":"同人誌·汉化"},
            {"id":"wn-03","title":"夏夜列车 一","author":"夏川（演示）","cover":"art/05.svg","url":"/offline-sample/wn/wn-03/","intro":"（离线演示 · 合成数据）末班列车驶出站台，车窗外的灯一盏一盏往后退。","kind":"单行本·汉化"},
            {"id":"wn-04","title":"夏夜列车 二","author":"夏川（演示）","cover":"art/06.svg","url":"/offline-sample/wn/wn-04/","intro":"（离线演示 · 合成数据）车厢里只剩两位乘客，广播报出一个不存在的小站。","kind":"单行本·汉化"},
            {"id":"wn-05","title":"海风信箱 一","author":"汐见（演示）","cover":"art/07.svg","url":"/offline-sample/wn/wn-05/","intro":"（离线演示 · 合成数据）海边的旧信箱里躺着一封没有寄出的信。","kind":"同人誌·日语"},
            {"id":"wn-06","title":"海风信箱 二","author":"汐见（演示）","cover":"art/08.svg","url":"/offline-sample/wn/wn-06/","intro":"（离线演示 · 合成数据）信纸背面写着一个日期，正好是今天。","kind":"同人誌·日语"},
          ],
        },
        "短篇@11": {
          page1: [],
        },
        "短篇@16": {
          page1: [],
        },
        "短篇@20": {
          page1: [],
        },
      },
    };

    // 动态发现夹具匹配：地址规范化为 https://www.wn10.shop，且 exploreUrl 为 <js> 动态表达式（含 getBookSourceUrl 或 <js>）。
    function dynamicExploreFixture(source) {
      if (!source || typeof source !== 'object') return null;
      const site = String(source.url || source.bookSourceUrl || '').trim().replace(/\/+$/, '').toLowerCase();
      if (site !== 'https://www.wn10.shop') return null;
      const exploreUrl = String(source.exploreUrl ?? '');
      if (!exploreUrl.includes('getBookSourceUrl') && !exploreUrl.includes('<js>')) return null;
      return DYNAMIC_EXPLORE_FIXTURE;
    }
    // 发现分类：夹具源由 exploreItems 生成与 parseExplore 同形状的 sections（title 项作 section 标题）；其他源返回现有静态 sections。
    // 注：全局已有 const discoverCategories（发现页 6 个样例分类，03-discover.js 作为数组使用），故函数名用 sourceDiscoverCategories。
    function sourceDiscoverCategories(source) {
      const fixture = dynamicExploreFixture(source);
      if (!fixture) return Array.isArray(source?.sections) ? source.sections : [];
      const sections = [];
      let section = null;
      fixture.exploreItems.forEach(item => {
        const id = `entry-${item.index}`;
        if (item.type === 'title') {
          section = { title: item.title, style: { layout_flexBasisPercent: 1, layout_wrapBefore: true }, entries: [] };
          sections.push(section);
          return;
        }
        if (!section) { section = { title: '', entries: [] }; sections.push(section); }
        if (item.type === 'button') {
          section.entries.push({ id, title: item.title, type: 'button', action: item.action, style: { layout_flexBasisPercent: 0.23 } });
          return;
        }
        const dynamic = /^\s*(?:@js:|<js>|javascript:)/i.test(String(item.url || ''));
        section.entries.push({ id, title: item.title, type: 'link', url: item.url, style: { layout_flexBasisPercent: 0.23 }, dynamic: dynamic || undefined });
      });
      return sections.filter(item => item.entries.length);
    }
    function discoverEntry(source, entryId) {
      if (!source || typeof source !== 'object' || !entryId) return null;
      for (const section of sourceDiscoverCategories(source)) {
        const entry = (section.entries || []).find(item => item.id === entryId);
        if (entry) return { section, entry };
      }
      return null;
    }
    // 夹具分类结果回放：sampleResults 键 = 分类 title（同名分类用 title@index）；缺键或该页未收录 = unrecorded，空数组 = empty。
    function discoverCategoryBooks(source, entryId, page) {
      const fixture = dynamicExploreFixture(source);
      if (!fixture) return null;
      const match = discoverEntry(source, entryId);
      if (!match || match.entry.type !== 'link') return null;
      const entry = match.entry;
      const index = Number(String(entry.id).replace(/^entry-/, ''));
      const duplicated = fixture.exploreItems.filter(item => item.type === 'link' && item.title === entry.title).length > 1;
      const record = fixture.sampleResults[duplicated ? `${entry.title}@${index}` : entry.title];
      const pageKey = `page${Math.max(1, Math.floor(Number(page) || 1))}`;
      const books = record && record[pageKey];
      if (!Array.isArray(books)) return { state: 'unrecorded' };
      if (!books.length) return { state: 'empty' };
      return { state: 'ok', books };
    }
    // 夹具按钮动作：仅「清图片线路缓存」可离线演示；非 button 返回 null。
    function discoverEntryAction(source, entry) {
      if (!entry || entry.type !== 'button') return null;
      if (dynamicExploreFixture(source) && entry.title === '清图片线路缓存') return { ok: true, kind: 'clear-image-host' };
      return { ok: false, reason: '未知动作，离线演示不可用' };
    }

    // ===== 第二轮改稿：书源字段分组、规则对象元数据与离线演示案例（只读常量，不进 state）=====
    // 规则对象元数据：顺序 ruleSearch → ruleExplore → ruleBookInfo → ruleToc → ruleContent；keyField 为判断该对象是否有内容的关键字段。
    const sourceRuleObjectDefs = [
      { key: 'ruleSearch', title: '搜索规则', keyField: 'bookList', fields: ['bookList', 'bookUrl', 'coverUrl', 'name', 'checkKeyWord', 'author', 'kind', 'lastChapter', 'intro', 'wordCount', 'updateTime'] },
      { key: 'ruleExplore', title: '发现规则', keyField: 'bookList', fields: ['bookList', 'bookUrl', 'coverUrl', 'name', 'author', 'kind', 'lastChapter', 'intro', 'wordCount', 'updateTime'] },
      { key: 'ruleBookInfo', title: '详情规则', keyField: 'name', fields: ['author', 'coverUrl', 'intro', 'kind', 'name', 'init', 'lastChapter', 'tocUrl', 'wordCount', 'canReName', 'downloadUrls', 'updateTime'] },
      { key: 'ruleToc', title: '目录规则', keyField: 'chapterList', fields: ['chapterList', 'chapterName', 'chapterUrl', 'updateTime', 'preUpdateJs', 'nextTocUrl', 'isVolume', 'isPay', 'isVip'] },
      { key: 'ruleContent', title: '正文规则', keyField: 'content', fields: ['content', 'imageStyle', 'nextContentUrl', 'imageDecode', 'replaceRegex', 'sourceRegex', 'title', 'payAction'] },
    ];
    // 顶层字段分组映射：key 用作 data-field-group 取值；fields[].raw 为书源原字段，app 为 app 侧字段名（— 表示该侧无对应字段）。
    const sourceFieldGroups = [
      {
        key: 'identity',
        title: '基础标识',
        fields: [
          { raw: 'bookSourceName', app: 'name' },
          { raw: 'bookSourceUrl', app: 'url' },
          { raw: 'bookSourceGroup', app: 'group' },
          { raw: 'bookSourceType', app: 'bookSourceType' },
          { raw: 'bookSourceComment', app: '—' },
          { raw: 'lastUpdateTime', app: 'updatedAt' },
        ],
      },
      {
        key: 'request',
        title: '地址与请求',
        fields: [
          { raw: 'searchUrl', app: 'searchUrl' },
          { raw: 'exploreUrl', app: 'exploreUrl' },
          { raw: 'checkKeyWord', app: 'checkKeyWord' },
          { raw: 'header', app: 'header' },
          { raw: 'jsLib', app: '—' },
          { raw: 'loginUrl', app: '—' },
        ],
      },
      {
        key: 'state',
        title: '启停与能力',
        fields: [
          { raw: 'enabled', app: 'enabled' },
          { raw: 'enabledExplore', app: 'discoverEnabled' },
          { raw: '—', app: 'searchEnabled', note: '仅 app' },
          { raw: '—', app: 'searchCapable', note: '派生' },
          { raw: '—', app: 'discoverCapable', note: '派生' },
          { raw: '—', app: 'local', note: '本地示例' },
          { raw: 'offlineSample / sampleMarker / replayPathPrefix', app: '—', note: '原型内部 · 仅离线回放' },
        ],
      },
      {
        key: 'rules',
        title: '规则对象索引',
        fields: sourceRuleObjectDefs.map(def => ({ raw: def.key, app: def.key, note: `${def.title}存在性摘要` })),
      },
    ];
    // 规则检查 / 规则调试的固定文案（精确文本）。
    const sourceDebugCopy = {
      badge: '离线演示 · 预置结果',
      empty: '演示案例已命中，但返回结果为空。',
      unknown: '该输入暂无演示案例，请尝试示例关键词或 URL。',
      failed: '预置演示失败（未发起真实请求）。',
      loading: '加载演示结果…',
      retry: '重试',
      disabledNote: '该来源已停用；规则检查与规则调试不受启停影响。',
      noSearchNote: '未识别搜索结构，规则检查仅展示已保存字段。',
      unknownSourceNote: '该来源暂无内置演示场景。',
      requestNotSent: '演示请求描述（未发送）',
      jsNotExecuted: '离线演示，不执行 JS 后处理',
      retainedNote: '原文未保留',
    };
    // 预置调试案例（常量数据，不进 state）。snippet.text 为脱敏/裁剪后的短片段（≤120 字符，truncated:true）；
    // postprocess.executed 恒为 false：离线演示不执行 JS 后处理，@js: 片段仅作数据形态展示。
    // 字段覆盖六类规则表达力：选择器 / 多值拼接 / JS 后处理 / URL 模板变量 / 请求态控制 / 容错。
    const sourceDebugCases = [
      // ---- 文字主线：南窗小集（south）----
      {
        id: 'south-search-ok',
        mainline: 'text',
        sourceUrl: 'https://south.modu.example/',
        match: { key: '潮汐档案', urlContains: '/search', keyIncludes: '潮汐' },
        input: { key: '潮汐档案', url: '' },
        request: {
          method: 'GET',
          url: 'https://south.modu.example/search?q={{key}}',
          headers: { Accept: 'text/html' },
          note: '演示请求描述（未发送）',
        },
        snippet: {
          label: '搜索结果列表片段',
          origin: 'fixtures/01-liubai-single.json 同构结构节选（脱敏/裁剪）',
          text: '<li class="book"><a href="/book/8">潮汐档案</a><span class="author">许青川</span></li>',
          truncated: true,
        },
        hit: { field: 'ruleSearch.bookList', selector: 'class.book-list@tag.li', value: '列表命中 1 条' },
        postprocess: { kind: 'none', summary: '无后处理', code: '', executed: false },
        final: { label: '最终结果', value: '《潮汐档案》', items: ['潮汐档案 · 许青川'] },
        outcome: 'ok',
        failure: null,
      },
      {
        id: 'south-search-empty',
        mainline: 'text',
        sourceUrl: 'https://south.modu.example/',
        match: { key: '雾中灯塔' },
        input: { key: '雾中灯塔', url: '' },
        request: { method: 'GET', url: 'https://south.modu.example/search?q={{key}}', headers: {}, note: '演示请求描述（未发送）' },
        snippet: {
          label: '搜索结果列表片段',
          origin: 'fixtures/01-liubai-single.json 同构结构节选（脱敏/裁剪）',
          text: '<ul class="book-list"></ul>',
          truncated: true,
        },
        hit: { field: 'ruleSearch.bookList', selector: 'class.book-list@tag.li', value: '列表命中 0 条' },
        postprocess: { kind: 'none', summary: '无后处理', code: '', executed: false },
        final: { label: '最终结果', value: '0 条', items: [] },
        outcome: 'empty',
        failure: null,
      },
      {
        id: 'south-search-failed',
        mainline: 'text',
        sourceUrl: 'https://south.modu.example/',
        match: { urlContains: '/search?fail' },
        input: { key: '', url: 'https://south.modu.example/search?fail=1' },
        request: { method: 'GET', url: 'https://south.modu.example/search?fail=1', headers: {}, note: '演示请求描述（未发送）' },
        snippet: {
          label: '搜索结果列表片段',
          origin: '预置失败样例（脱敏/裁剪）',
          text: '<div class="notice">演示：站点暂时不可用（预置失败）</div>',
          truncated: true,
        },
        hit: { field: 'ruleSearch.bookList', selector: 'class.book-list@tag.li', value: '未命中' },
        postprocess: { kind: 'none', summary: '无后处理', code: '', executed: false },
        final: { label: '最终结果', value: '未得到结果', items: [] },
        outcome: 'failed',
        failure: { reason: '预置演示：站点返回 503，未取得搜索列表', retryable: true },
      },
      {
        id: 'south-multi-value',
        mainline: 'text',
        sourceUrl: 'https://south.modu.example/',
        match: { key: '多值拼接' },
        input: { key: '多值拼接', url: '' },
        request: { method: 'GET', url: 'https://south.modu.example/search?q={{key}}', headers: {}, note: '演示请求描述（未发送）' },
        snippet: {
          label: '搜索结果列表片段',
          origin: '多值拼接表达力样例（脱敏/裁剪）',
          text: '<div class="list-item"><span class="author">作者：许青川</span><span class="name">潮汐档案</span></div>',
          truncated: true,
        },
        hit: {
          field: 'ruleSearch.author',
          selector: '.list-col||.list-item||.thumb-overlay-guess_likes@text&&class.author@text##作者：(.*)##$1##',
          value: '作者字段：许青川（多值拼接与替换）',
        },
        postprocess: { kind: 'replace', summary: '正则替换 ##作者：(.*)##$1##（离线演示，不执行）', code: '##作者：(.*)##$1##', executed: false },
        final: { label: '最终结果', value: '《潮汐档案》', items: ['潮汐档案 · 许青川'] },
        outcome: 'ok',
        failure: null,
      },
      {
        id: 'south-text-nodes',
        mainline: 'text',
        sourceUrl: 'https://south.modu.example/',
        match: { urlContains: '/chapter/' },
        input: { key: '', url: 'https://south.modu.example/chapter/8/1' },
        request: { method: 'GET', url: 'https://south.modu.example/chapter/8/1', headers: {}, note: '演示请求描述（未发送）' },
        snippet: {
          label: '正文 HTML 片段',
          origin: '正文选择器表达力样例（脱敏/裁剪）',
          text: '<div id="chaptercontent"><p>潮位站的钥匙比许照想象中沉。</p><p>她把它插进锁孔，转了两次。</p></div>',
          truncated: true,
        },
        hit: { field: 'ruleContent.content', selector: '#chaptercontent@textNodes', value: '正文节点 2 段' },
        postprocess: { kind: 'none', summary: '无后处理', code: '', executed: false },
        final: { label: '最终结果', value: '潮位站的钥匙比许照想象中沉。她把它插进锁孔，转了两次。', items: ['第 1 段', '第 2 段'] },
        outcome: 'ok',
        failure: null,
      },
      {
        id: 'south-jsonpath',
        mainline: 'text',
        sourceUrl: 'https://south.modu.example/',
        match: { urlContains: '/api/search' },
        input: { key: '潮汐档案', url: 'https://south.modu.example/api/search?q=潮汐档案' },
        request: { method: 'GET', url: 'https://south.modu.example/api/search?q={{key}}', headers: { Accept: 'application/json' }, note: '演示请求描述（未发送）' },
        snippet: {
          label: 'JSON 结果片段',
          origin: 'JSON API 返回节选（脱敏/裁剪）',
          text: '[{"name":"潮汐档案","author":"许青川"},{"name":"雾港来信","author":"林屿"}]',
          truncated: true,
        },
        hit: { field: 'ruleSearch.bookList', selector: '$[*]', value: 'JSONPath 命中 2 条' },
        postprocess: { kind: 'none', summary: '无后处理', code: '', executed: false },
        final: { label: '最终结果', value: '《潮汐档案》等 2 本', items: ['潮汐档案 · 许青川', '雾港来信 · 林屿'] },
        outcome: 'ok',
        failure: null,
      },
      {
        id: 'south-js-postprocess',
        mainline: 'text',
        sourceUrl: 'https://south.modu.example/',
        match: { urlContains: '/chapter/8/3' },
        input: { key: '', url: 'https://south.modu.example/chapter/8/3' },
        request: { method: 'GET', url: 'https://south.modu.example/chapter/8/3', headers: {}, note: '演示请求描述（未发送）' },
        snippet: {
          label: '正文图片地址片段',
          origin: 'JS 后处理表达力样例（脱敏/裁剪）',
          text: '<div class="content"><img data-original="art/03.svg"></div>',
          truncated: true,
        },
        hit: { field: 'ruleContent.content', selector: 'class.content@tag.img@data-original', value: '图片地址 1 条' },
        postprocess: {
          kind: 'js-demo',
          summary: '@js: 将图片地址拼成 img 标签（离线演示，不执行）',
          code: 'list += "<img src=\\"" + result[i] + "\\">";',
          executed: false,
        },
        final: { label: '最终结果', value: '<img src="art/03.svg">', items: ['art/03.svg'] },
        outcome: 'ok',
        failure: null,
      },
      {
        id: 'south-url-template',
        mainline: 'text',
        sourceUrl: 'https://south.modu.example/',
        match: { key: '潮汐档案', urlContains: '/search?q=' },
        input: { key: '潮汐档案', url: 'https://south.modu.example/search?q=潮汐档案' },
        request: {
          method: 'GET',
          url: "https://south.modu.example/search?q={{key}}&page={{page}}&offset={{(page - 1) * 20}}&host={{bhost()}}&from={{Get('url')}}",
          headers: {},
          note: '演示请求描述（未发送）',
        },
        snippet: {
          label: '搜索结果列表片段',
          origin: 'URL 模板变量表达力样例（脱敏/裁剪）',
          text: '<li class="book"><a href="/book/8">潮汐档案</a><span class="author">许青川</span></li>',
          truncated: true,
        },
        hit: { field: 'ruleSearch.bookList', selector: 'class.book-list@tag.li', value: '列表命中 1 条' },
        postprocess: { kind: 'none', summary: '无后处理', code: '', executed: false },
        final: { label: '最终结果', value: '《潮汐档案》', items: ['潮汐档案 · 许青川'] },
        outcome: 'ok',
        failure: null,
      },
      {
        id: 'south-url-template-empty',
        mainline: 'text',
        sourceUrl: 'https://south.modu.example/',
        match: { key: '空模板' },
        input: { key: '空模板', url: '' },
        request: { method: 'GET', url: 'https://south.modu.example/search?q={{@@}}', headers: {}, note: '演示请求描述（未发送）' },
        snippet: {
          label: '搜索结果列表片段',
          origin: '空模板异常样例（脱敏/裁剪）',
          text: '<ul class="book-list"><li class="book">（未生成结果）</li></ul>',
          truncated: true,
        },
        hit: { field: 'ruleSearch.bookList', selector: 'class.book-list@tag.li', value: '未命中（URL 模板为空）' },
        postprocess: { kind: 'none', summary: '无后处理', code: '', executed: false },
        final: { label: '最终结果', value: '未得到结果', items: [] },
        outcome: 'failed',
        failure: { reason: 'URL 模板变量 {{@@}} 为空，演示请求未生成', retryable: false },
      },
      {
        id: 'south-request-controls',
        mainline: 'text',
        sourceUrl: 'https://south.modu.example/',
        match: { key: '请求态', keyIncludes: '请求' },
        input: { key: '请求态', url: '' },
        request: {
          method: 'POST',
          url: 'https://south.modu.example/search',
          headers: { 'Content-Type': 'application/x-www-form-urlencoded', Referer: 'https://south.modu.example/' },
          body: 'q={{key}}&page={{page}}',
          charset: 'GBK',
          webView: true,
          concurrentRate: '2次/秒',
          note: '演示请求描述（未发送）',
        },
        snippet: {
          label: '搜索结果列表片段',
          origin: '请求态控制表达力样例（脱敏/裁剪）',
          text: '<li class="book"><a href="/book/8">潮汐档案</a><span class="author">许青川</span></li>',
          truncated: true,
        },
        hit: { field: 'ruleSearch.bookList', selector: 'class.book-list@tag.li', value: '列表命中 1 条' },
        postprocess: { kind: 'none', summary: '无后处理', code: '', executed: false },
        final: { label: '最终结果', value: '《潮汐档案》', items: ['潮汐档案 · 许青川'] },
        outcome: 'ok',
        failure: null,
      },
      {
        id: 'south-fault-tolerance',
        mainline: 'text',
        sourceUrl: 'https://south.modu.example/',
        match: { key: '容错' },
        input: { key: '容错', url: '' },
        request: { method: 'GET', url: 'https://south.modu.example/search?q={{key}}', headers: {}, note: '演示请求描述（未发送）' },
        snippet: {
          label: '容错规则片段',
          origin: '容错表达力样例（脱敏/裁剪）',
          text: 'try{ list = class.book-list@tag.li || class.list-item@tag.li }catch(e){ list = [] } result || "默认书名"',
          truncated: true,
        },
        hit: { field: 'ruleSearch.bookList', selector: 'class.book-list@tag.li||class.list-item@tag.li', value: '列表命中 1 条（备选选择器）' },
        postprocess: {
          kind: 'js-demo',
          summary: 'try/catch 与 result||默认值（离线演示，不执行）',
          code: 'try { result = result.match(/…/)[1]; } catch (e) { result = ""; } result || "默认书名";',
          executed: false,
        },
        final: { label: '最终结果', value: '《潮汐档案》', items: ['潮汐档案 · 许青川'] },
        outcome: 'ok',
        failure: null,
      },
      // ---- 图片主线：图库漫画（tuku）----
      {
        id: 'tuku-search-ok',
        mainline: 'image',
        sourceUrl: 'https://www.tuku.cc/',
        match: { key: '和青梅竹马之间不会有恋爱喜剧', urlContains: '/search', keyIncludes: '青梅竹马' },
        input: { key: '和青梅竹马之间不会有恋爱喜剧', url: '' },
        request: {
          method: 'GET',
          url: 'https://www.tuku.cc/search?title={{key}}',
          headers: { Referer: 'https://www.tuku.cc/' },
          note: '演示请求描述（未发送）',
        },
        snippet: {
          label: '搜索结果列表片段',
          origin: 'fixtures/04-tuku-comic.json · search.hit 节选（脱敏/裁剪）',
          text: '<div class="swiper-card-item" title="和青梅竹马之间不会有恋爱喜剧"><a href="/offline-sample/comic/tk-g02-1/"></a></div>',
          truncated: true,
        },
        hit: { field: 'ruleSearch.bookList', selector: 'class.hidden@class.swiper-card-item', value: '列表命中 1 条' },
        postprocess: { kind: 'none', summary: '无后处理', code: '', executed: false },
        final: { label: '最终结果', value: '《和青梅竹马之间不会有恋爱喜剧》', items: ['和青梅竹马之间不会有恋爱喜剧 · 青叶遥（演示）'] },
        outcome: 'ok',
        failure: null,
      },
      {
        id: 'tuku-comics-card',
        mainline: 'image',
        sourceUrl: 'https://www.tuku.cc/',
        match: { urlContains: '/comics-region' },
        input: { key: '', url: 'https://www.tuku.cc/comics-region1-tag1-status1-p1/' },
        request: {
          method: 'GET',
          url: 'https://www.tuku.cc/comics-region1-tag1-status1-p{{page}}/',
          headers: { Referer: 'https://www.tuku.cc/' },
          note: '演示请求描述（未发送）',
        },
        snippet: {
          label: '分类结果卡片片段',
          origin: '分类卡片选择器表达力样例（脱敏/裁剪）',
          text: '<a class="comics-card" href="/comic/tk-g01-1/"><span class="comics-title">热血短篇 一</span></a>',
          truncated: true,
        },
        hit: { field: 'ruleExplore.bookList', selector: 'class.comics-card', value: '列表命中 1 条' },
        postprocess: { kind: 'none', summary: '无后处理', code: '', executed: false },
        final: { label: '最终结果', value: '《热血短篇 一》', items: ['热血短篇 一'] },
        outcome: 'ok',
        failure: null,
      },
      {
        id: 'tuku-search-empty',
        mainline: 'image',
        sourceUrl: 'https://www.tuku.cc/',
        match: { key: '不存在的漫画' },
        input: { key: '不存在的漫画', url: '' },
        request: { method: 'GET', url: 'https://www.tuku.cc/search?title={{key}}', headers: {}, note: '演示请求描述（未发送）' },
        snippet: {
          label: '搜索结果列表片段',
          origin: 'fixtures/04-tuku-comic.json · search.unknown 节选（脱敏/裁剪）',
          text: '<div class="hidden"></div>',
          truncated: true,
        },
        hit: { field: 'ruleSearch.bookList', selector: 'class.hidden@class.swiper-card-item', value: '列表命中 0 条' },
        postprocess: { kind: 'none', summary: '无后处理', code: '', executed: false },
        final: { label: '最终结果', value: '0 条', items: [] },
        outcome: 'empty',
        failure: null,
      },
      {
        id: 'tuku-search-failed',
        mainline: 'image',
        sourceUrl: 'https://www.tuku.cc/',
        match: { key: '潮汐档案' },
        input: { key: '潮汐档案', url: '' },
        request: { method: 'GET', url: 'https://www.tuku.cc/search?title={{key}}', headers: {}, note: '演示请求描述（未发送）' },
        snippet: {
          label: '搜索结果列表片段',
          origin: '预置失败样例（脱敏/裁剪）',
          text: '<div class="comic-cover"><img src="art/99-missing.svg"></div>',
          truncated: true,
        },
        hit: { field: 'ruleSearch.coverUrl', selector: 'class.swiper-card-item-img@tag.img@src', value: '封面地址缺失' },
        postprocess: { kind: 'none', summary: '无后处理', code: '', executed: false },
        final: { label: '最终结果', value: '未得到结果', items: [] },
        outcome: 'failed',
        failure: { reason: '样例图片地址缺失（art/99-missing.svg，预置失败）', retryable: true },
      },
      {
        id: 'tuku-js-postprocess',
        mainline: 'image',
        sourceUrl: 'https://www.tuku.cc/',
        match: { urlContains: '/offline-sample/comic/' },
        input: { key: '', url: 'https://www.tuku.cc/offline-sample/comic/tk-g02-1/chapter-1/' },
        request: {
          method: 'GET',
          url: 'https://www.tuku.cc/offline-sample/comic/tk-g02-1/chapter-1/',
          headers: { Referer: 'https://www.tuku.cc/' },
          note: '演示请求描述（未发送）',
        },
        snippet: {
          label: '正文图片地址片段',
          origin: 'fixtures/04-tuku-comic.json · ruleContent.content 节选（脱敏/裁剪）',
          text: '<div class="content"><img data-original="art/03.svg"><img data-original="art/04.svg"></div>',
          truncated: true,
        },
        hit: { field: 'ruleContent.content', selector: 'class.content@tag.img@data-original', value: '图片地址 2 条' },
        postprocess: {
          kind: 'js-demo',
          summary: '@js: 将图片地址逐行拼成 img 标签（离线演示，不执行）',
          code: 'result = result.split("\\n"); list += "　　<img src=\\"" + result[i] + "\\">\\n";',
          executed: false,
        },
        final: { label: '最终结果', value: '<img src="art/03.svg">', items: ['art/03.svg', 'art/04.svg'] },
        outcome: 'ok',
        failure: null,
      },
    ];
