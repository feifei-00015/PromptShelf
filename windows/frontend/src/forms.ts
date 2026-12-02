import { api, errorMessage } from './api';
import { notify, state } from './state';
import type { Folder } from './types';
import { h, showModal } from './ui';
import { t } from './i18n';

export function openFolderDialog(parentID: string | null): void {
  const input = h('input', { class: 'text-input', placeholder: t('文件夹名称'), maxlength: '80' });
  const error = h('p', { class: 'form-error hidden' });
  showModal({
    title: parentID ? t('新建子文件夹') : t('新建文件夹'),
    body: [h('label', { class: 'field' }, h('span', {}, t('名称')), input), error],
    actions: [
      { label: t('取消'), variant: 'ghost' },
      {
        label: t('创建'), variant: 'primary',
        disabled: () => input.value.trim().length === 0,
        onClick: async () => {
          if (!input.value.trim()) {
            error.textContent = t('文件夹名称不能为空');
            error.classList.remove('hidden');
            return false;
          }
          try {
            state.library = await api.createFolder(input.value.trim(), parentID);
            if (parentID) state.explorer.expanded.add(parentID);
            notify();
          } catch (createError) {
            error.textContent = errorMessage(createError);
            error.classList.remove('hidden');
            return false;
          }
        },
      },
    ],
  });
  requestAnimationFrame(() => input.focus());
}

export function openRenameFolderDialog(folder: Folder): void {
  const input = h('input', { class: 'text-input', value: folder.name, maxlength: '80' });
  const error = h('p', { class: 'form-error hidden' });
  showModal({
    title: t('重命名文件夹'),
    body: [h('label', { class: 'field' }, h('span', {}, t('名称')), input), error],
    actions: [
      { label: t('取消'), variant: 'ghost' },
      {
        label: t('保存'), variant: 'primary',
        disabled: () => input.value.trim().length === 0,
        onClick: async () => {
          try {
            state.library = await api.renameFolder(folder.id, input.value.trim());
            notify();
          } catch (renameError) {
            error.textContent = errorMessage(renameError);
            error.classList.remove('hidden');
            return false;
          }
        },
      },
    ],
  });
  requestAnimationFrame(() => input.focus());
}

