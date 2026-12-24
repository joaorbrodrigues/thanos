import { LightningElement, api } from 'lwc';

const normalize = (text) =>
    text
        .normalize('NFD')
        .replace(/[\u0300-\u036f]/g, '')
        .toLowerCase();

/** Lista de opções (campos ou objetos) com busca por digitação, que o lightning-combobox não oferece. */
export default class PurgeFieldPicker extends LightningElement {
    @api name;
    @api label;
    @api options = [];
    @api value;

    isOpen = false;
    // Nulo enquanto o usuário não digita: a lista mostra tudo e o campo mostra a seleção.
    searchText = null;
    activeIndex = -1;
    showError = false;
    shouldScroll = false;

    @api
    reportValidity() {
        this.showError = !this.value;
        return !this.showError;
    }

    get errorMessage() {
        // O valor também pode ser preenchido por quem usa o componente, e aí o erro deixa de valer.
        return this.showError && !this.value ? 'Selecione uma opção da lista.' : '';
    }

    renderedCallback() {
        if (this.shouldScroll) {
            this.shouldScroll = false;
            this.template.querySelector('[data-active="true"]')?.scrollIntoView({ block: 'nearest' });
        }
    }

    get matches() {
        const words = normalize(this.searchText ?? '')
            .split(/\s+/)
            .filter(Boolean);
        return this.options.filter((option) => {
            const text = normalize(`${option.label} ${option.value}`);
            return words.every((word) => text.includes(word));
        });
    }

    get rows() {
        return this.matches.map((option, index) => {
            const isActive = index === this.activeIndex;
            const isSelected = option.value === this.value;
            return {
                id: `option-${index}`,
                value: option.value,
                label: option.label,
                isActive: String(isActive),
                ariaSelected: String(isSelected),
                className:
                    'option slds-media slds-listbox__option slds-listbox__option_plain slds-media_small' +
                    (isActive ? ' slds-has-focus' : '') +
                    (isSelected ? ' selected' : '')
            };
        });
    }

    get hasNoRows() {
        return this.matches.length === 0;
    }

    get inputValue() {
        return this.searchText ?? this.options.find((option) => option.value === this.value)?.label ?? '';
    }

    get activeId() {
        return this.isOpen && this.activeIndex >= 0 && !this.hasNoRows ? `option-${this.activeIndex}` : null;
    }

    get ariaExpanded() {
        return String(this.isOpen);
    }

    get ariaInvalid() {
        return String(Boolean(this.errorMessage));
    }

    get formClass() {
        return `slds-form-element${this.errorMessage ? ' slds-has-error' : ''}`;
    }

    get comboboxClass() {
        return (
            'slds-combobox slds-dropdown-trigger slds-dropdown-trigger_click' + (this.isOpen ? ' slds-is-open' : '')
        );
    }

    handleOpen(event) {
        if (!this.isOpen) {
            this.open();
        }
        // Com o texto selecionado, basta digitar para trocar o campo. O clique desfaz a seleção feita no foco.
        if (this.searchText === null) {
            event.target.select();
        }
    }

    handleInput(event) {
        this.searchText = event.target.value;
        this.isOpen = true;
        this.activeIndex = 0;
        this.shouldScroll = true;
    }

    handleNativeChange(event) {
        // Só o evento change deste componente, com o campo escolhido, interessa a quem o usa.
        event.stopPropagation();
    }

    handleKeyDown(event) {
        if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
            event.preventDefault();
            this.moveActive(event.key === 'ArrowDown' ? 1 : -1);
        } else if (event.key === 'Enter' && this.isOpen) {
            event.preventDefault();
            const option = this.matches[this.activeIndex];
            if (option) {
                this.select(option.value);
            }
        } else if (event.key === 'Escape' && this.isOpen) {
            event.preventDefault();
            event.stopPropagation();
            this.close();
        }
    }

    handleListMouseDown(event) {
        // Mantém o foco no campo: sem isso, a lista fecharia antes do clique ou ao usar a rolagem.
        event.preventDefault();
    }

    handleOptionClick(event) {
        this.select(event.currentTarget.dataset.value);
    }

    handleBlur() {
        this.close();
    }

    moveActive(step) {
        if (!this.isOpen) {
            this.open();
            return;
        }
        const last = this.matches.length - 1;
        this.activeIndex = Math.max(0, Math.min(this.activeIndex + step, last));
        this.shouldScroll = true;
    }

    open() {
        this.isOpen = true;
        this.activeIndex = this.matches.findIndex((option) => option.value === this.value);
        this.shouldScroll = true;
    }

    close() {
        this.isOpen = false;
        this.searchText = null;
        this.activeIndex = -1;
    }

    select(value) {
        this.close();
        if (value !== this.value) {
            this.dispatchEvent(new CustomEvent('change', { detail: { value } }));
        }
    }
}
