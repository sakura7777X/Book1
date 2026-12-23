// 注入每个章节页面：放入样式表，并给段落、插图、开头标题打上标记，供样式表使用。
(function () {
  var css = __LUMINA_CSS__;
  var style = document.createElement('style');
  style.id = 'lumina-style';
  style.textContent = css;
  (document.head || document.documentElement).appendChild(style);

  function mark() {
    // 移到最后，保证排在书自带的样式之后。
    if (document.head) { document.head.appendChild(style); }
    var body = document.body;
    if (!body) { return; }

    Array.prototype.forEach.call(document.querySelectorAll('p'), function (p) {
      var align = getComputedStyle(p).textAlign;
      var text = p.textContent.replace(/\s/g, '');
      if (align === 'center' || align === 'right' || align === 'end' || !text) { return; }
      // 书里已经用全角空格缩进的，去掉空格，避免缩进加倍。
      var walker = document.createTreeWalker(p, NodeFilter.SHOW_TEXT);
      var first = walker.nextNode();
      if (first) { first.nodeValue = first.nodeValue.replace(/^[\s\u3000\u00a0]+/, ''); }
      p.classList.add('lumina-paragraph');
    });

    Array.prototype.forEach.call(document.querySelectorAll('img'), function (img) {
      var parent = img.parentElement;
      if (!parent || parent.textContent.replace(/\s/g, '') === '' || parent === body) { img.classList.add('lumina-figure'); }
    });

    var heading = document.querySelector('h1, h2, h3');
    if (heading && heading.textContent.trim()) {
      var range = document.createRange();
      range.setStart(body, 0);
      range.setEndBefore(heading);
      var before = range.cloneContents();
      if (!before.textContent.trim() && !before.querySelector('img, svg')) { heading.classList.add('lumina-opening'); }
    }
  }
  // 选区被点掉时告诉 App，好收起划词气泡。
  var selecting = false;
  document.addEventListener('selectionchange', function () {
    var active = !window.getSelection().isCollapsed;
    if (selecting && !active) { webkit.messageHandlers.luminaSelectionCleared.postMessage(null); }
    selecting = active;
  });

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', mark);
  } else {
    mark();
  }
})();
