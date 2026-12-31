# Задача для парсинга категорий
class ParseCategoriesJob < ApplicationJob
  queue_as :parser

  def perform(limit: nil, task_id: nil)
    # Если task_id передан, используем существующую задачу, иначе создаем новую
    task = task_id ? ParserTask.find(task_id) : create_parser_task('categories', limit: limit)
    
    # Проверяем, не остановлена ли задача перед началом выполнения
    check_task_not_stopped!(task)
    
    task.mark_as_running!
    
    notify_started('categories', limit: limit)
    start_time = Time.current
    
    stats = {
      processed: 0,
      created: 0,
      updated: 0,
      errors: 0
    }
    
    begin
      categories_data = IkeaApiService.fetch_categories

      if categories_data.present?
        process_categories(categories_data, task, stats, limit)
      else
        error_msg = 'IKEA вернула пустое дерево категорий'
        Rails.logger.error "ParseCategoriesJob: #{error_msg}"
        raise StandardError, error_msg
      end
      
      task.mark_as_completed!(stats)
      stats[:duration] = Time.current - start_time
      notify_completed('categories', stats)
      
      # Автоматически запускаем загрузку изображений для категорий
      # Не передаем лимит, чтобы загрузить изображения для всех категорий с remote_image_url
      Rails.logger.info "ParseCategoriesJob: Starting automatic download of category images"
      DownloadCategoryImagesJob.perform_later(limit: nil)
      
    rescue StandardError => e
      # Если задача была остановлена вручную - просто прерываем выполнение
      if e.message == 'Task was stopped manually'
        Rails.logger.info "ParseCategoriesJob: Task #{task.id} was stopped manually, aborting"
        return
      end
      
      error_message = humanize_categories_error(e)

      Rails.logger.error "ParseCategoriesJob error: #{error_message}\n#{e.backtrace.first(10).join("\n")}"
      task.mark_as_failed!(error_message)
      notify_error('categories', StandardError.new(error_message))
      # Не пробрасываем ошибку дальше, чтобы задача была помечена как failed
    rescue => e
      error_message = "Неожиданная ошибка парсинга категорий: #{e.class} — #{e.message}"
      Rails.logger.error "ParseCategoriesJob unexpected error: #{error_message}\n#{e.backtrace.first(10).join("\n")}"
      task.mark_as_failed!(error_message)
      notify_error('categories', StandardError.new(error_message))
    end
  end

  private

  def process_categories(categories_data, task, stats, limit)
    process_category_tree(categories_data, task, stats, limit)
  end

  def process_category_tree(nodes, task, stats, limit, parent_ids: [])
    return if limit && stats[:processed] >= limit
    
    # Проверяем, не остановлена ли задача
    check_task_not_stopped!(task)
    
    Array(nodes).each do |node|
      break if limit && stats[:processed] >= limit
      
      # Проверяем статус задачи в каждой итерации
      check_task_not_stopped!(task)
      
      ikea_id = node['id'] || node['categoryId']
      next unless ikea_id
      
      category_url = node['url'] || node['categoryUrl'] || ''
      
      # ФИЛЬТРАЦИЯ: Пропускаем служебные категории
      if should_skip_category?(ikea_id, category_url)
        Rails.logger.debug "ParseCategoriesJob: Skipping service category #{ikea_id} (#{node['name'] || node['categoryName']})"
        # Рекурсивно обрабатываем дочерние категории, даже если родительская служебная
        children = node['subs'] || node['children']
        if children && children.any?
          new_parent_ids = parent_ids + [ikea_id]
          process_category_tree(children, task, stats, limit, parent_ids: new_parent_ids)
        end
        next
      end
      
      category = Category.find_or_initialize_by(ikea_id: ikea_id)
      
      category_name = node['name'] || node['categoryName']
      
      # Перевод названия категории (только MyMemory)
      translated_name = if category_name.present?
                          begin
                            TranslationService.translate_with_my_memory(
                              category_name,
                              target_lang: 'ru',
                              source_lang: 'pl'
                            )
                          rescue => e
                            Rails.logger.warn("Translation failed for category #{category_name}: #{e.message}")
                            # Используем существующий перевод, если есть
                            category.translated_name || node['translatedName']
                          end
                        else
                          node['translatedName']
                        end
      
      category.assign_attributes(
        name: category_name,
        translated_name: translated_name,
        url: category_url,
        remote_image_url: node['im'] || node['imageUrl'] || node['remoteImageUrl'],
        parent_ids: parent_ids,
        is_deleted: false,
        is_important: node['isImportant'] || false,
        is_popular: node['isPopular'] || false
      )
      
      if category.new_record?
        category.save!
        stats[:created] += 1
      elsif category.changed?
        category.save!
        stats[:updated] += 1
      end
      
      stats[:processed] += 1
      task.increment_processed!
      
      # Рекурсивно обрабатываем дочерние категории
      # API возвращает дочерние категории в поле 'subs', а не 'children'
      children = node['subs'] || node['children']
      if children && children.any?
        new_parent_ids = parent_ids + [ikea_id]
        process_category_tree(children, task, stats, limit, parent_ids: new_parent_ids)
      end
    end
  end
  
  def humanize_categories_error(error)
    text = error.message.to_s
    hints = []

    if text.match?(/HTTP\s+404/i)
      hints << "IKEA не отдала дерево категорий. Актуальный адрес: #{IkeaApiService::CATEGORIES_URL}"
    elsif text.match?(/HTTP\s+403|Cloudflare|Forbidden/i)
      hints << "Сайт отклонил запрос. Проверьте PROXY_LIST и доступность IKEA через прокси."
    elsif text.include?("Ни один прокси не отвечает") || text.include?("Запрос без прокси не удался") || text.include?("no proxies configured")
      hints << "Проверьте PROXY_LIST и доступность прокси-серверов."
    elsif text.include?("Запрос не удался через")
      hints << "Часть прокси не ответила, часть вернула ошибку сайта. Смотрите детали по каждому адресу выше."
    end

    ([text] + hints).join("\n\n")
  end

  # Проверка, является ли категория служебной (нужно пропустить)
  def should_skip_category?(ikea_id, url)
    return false if url.blank?
    
    url_str = url.to_s.downcase
    
    # 1. Категории с фильтрами в URL (lower-price/?filters=...)
    return true if url_str.include?('filters=') || url_str.include?('filter=')
    
    # 2. Ссылки на гайды и руководства
    return true if url_str.include?('/product-guides/') || 
                   url_str.include?('/how-to/') || 
                   url_str.include?('/rooms/') && url_str.include?('/how-to/')
    
    # 3. Категории с UUID в ID, которые содержат "/" (специальные фильтры)
    if ikea_id.to_s.include?('/')
      # Проверяем, не является ли это обычной категорией с путем
      # Если URL содержит filters или это не обычный путь категории - пропускаем
      return true if url_str.include?('filters=') || url_str.include?('filter=')
    end
    
    # 4. Категории с паттерном lower-price (специальные фильтры)
    return true if url_str.include?('lower-price')
    
    false
  end
end


