// The three languages. Texts are written in simplified Chinese everywhere and turned into the chosen language here.
import {ENGLISH} from './english.js';

// Words that differ, not only their characters. Longer ones first.
const TRADITIONAL_WORDS = [['摄像头', '鏡頭'], ['录像', '錄影'], ['录不了像', '不能錄影'], ['相册', '相簿'], ['软件', '軟體'], ['网络', '網路'], ['屏幕', '螢幕'], ['芯片', '晶片'], ['菜单', '選單'],
  ['手柄', '手把'], ['一只', '一隻'], ['这里', '這裡'], ['里', '裡'], ['重连', '重新連線'], ['连接', '連線'], ['准备', '準備'], ['松手', '鬆手'], ['实时', '即時'], ['回复', '回覆'], ['注册', '註冊'], ['保存', '儲存'], ['配置', '設定'], ['标定', '校準'], ['没设置成', '沒設定成'], ['设置', '設定']];
const TRADITIONAL_CHARACTERS = new Map((
  '与與专專业業丝絲丢丟两兩个個临臨为為举舉么麼义義于於产產仅僅从從仪儀们們优優会會传傳伤傷体體侧側倾傾偿償储儲关關内內册冊写寫冲衝决決况況冻凍净淨凉涼减減几幾凭憑击擊则則刚剛创創删刪别別务務动動势勢区區协協单單占佔历歷压壓参參双雙发發变變叠疊'
  + '号號后後吗嗎听聽启啟员員响響唤喚围圍图圖圆圓坏壞块塊声聲处處备備复復够夠头頭夹夾娇嬌实實对對寻尋导導将將尔爾尝嘗层層属屬带帶帧幀并並库庫应應开開异異弃棄张張弯彎强強归歸当當录錄径徑态態总總户戶执執扩擴扫掃扬揚护護报報拟擬拥擁拦攔择擇挂掛损損'
  + '捡撿换換据據摄攝摆擺摇搖撑撐敛斂数數断斷无無旧舊时時显顯暂暫机機杂雜权權杆桿条條来來极極构構标標树樹样樣桥橋检檢横橫没沒测測浏瀏温溫滚滾滞滯满滿滤濾灭滅灯燈灵靈点點烫燙热熱状狀独獨环環现現电電画畫监監盖蓋盘盤着著码碼础礎确確碍礙离離种種积積'
  + '称稱稳穩竖竪签簽简簡类類红紅约約级級纯純纳納纹紋线線组組细細终終绍紹经經绑綁结結绕繞绘繪给給络絡绝絕统統继繼绪緒续續维維绿綠缓緩编編缩縮网網职職联聯脑腦脚腳脸臉节節范範获獲蓝藍虚虛补補装裝见見观觀规規视視览覽觉覺触觸计計订訂认認让讓训訓议議'
  + '记記讲講许許论論设設访訪证證识識诊診试試话話询詢该該详詳语語误誤说說请請读讀谁誰调調负負责責败敗账賬质質贴貼赖賴踪蹤躯軀车車轨軌转轉轮輪软軟轴軸轻輕载載较較辑輯输輸边邊达達过過运運还還这這进進远遠连連迟遲迹跡适適选選递遞逻邏遥遙采採释釋针針'
  + '钟鐘钥鑰钮鈕铺鋪链鏈销銷锁鎖错錯键鍵镜鏡长長闪閃闭閉问問闲閒间間阅閱阈閾队隊阵陣阶階际際随隨隐隱静靜页頁顶頂项項顺順须須顿頓预預颈頸频頻颗顆题題颜顏额額风風飞飛馈饋驱驅骂罵验驗骤驟髋髖鱼魚鲜鮮鳄鰐鸭鴨麦麥黄黃齐齊龄齡'
).match(/../g).map(([from, to]) => [from, to]));
const TAGS = {hans: 'zh-Hans', hant: 'zh-Hant', en: 'en'};

export function toTraditional(text) {
  const worded = TRADITIONAL_WORDS.reduce((result, [from, to]) => result.split(from).join(to), text);
  return [...worded].map(character => TRADITIONAL_CHARACTERS.get(character) ?? character).join('');
}

let language = 'hans';
export const languageTag = () => TAGS[language];
export function setLanguage(next) { language = next in TAGS ? next : 'hans'; }

/** One text in the chosen language. {0}, {1}… are filled in; texts that are not known stay as they are. */
export function t(text, ...values) {
  const translated = language === 'en' ? ENGLISH[text] ?? text : language === 'hant' ? toTraditional(text) : text;
  return translated.replace(/\{(\d)\}/g, (_, index) => String(values[index]));
}
/** A message of several texts joined with ' · '. */
export const tr = message => String(message).split(' · ').map(part => t(part)).join(' · ');

const HAS_CHINESE = /[\u4e00-\u9fff]/;
/** A name from the duck: its label, or in English its plain name when the label has no translation. */
export function nameFrom(label, name) {
  const text = t(label || name);
  return language === 'en' && (!label || HAS_CHINESE.test(text)) ? name.replace(/^e_/, '').replace(/_/g, ' ') : text;
}

/** Remembers the texts of a page as it was written, and returns a function that shows them in the chosen language. */
export function translatorOf(root) {
  const document = root.ownerDocument;
  const texts = [], labels = [];
  const walker = document.createTreeWalker(root, 4); // Text nodes.
  while (walker.nextNode()) {
    const node = walker.currentNode;
    if (HAS_CHINESE.test(node.data) && !node.parentElement.closest('[translate=no]')) texts.push([node, node.data]);
  }
  for (const element of root.querySelectorAll('[aria-label]')) labels.push([element, element.getAttribute('aria-label')]);
  return () => {
    document.documentElement.lang = languageTag();
    for (const [node, text] of texts) node.data = t(text);
    for (const [element, label] of labels) element.setAttribute('aria-label', t(label));
  };
}
